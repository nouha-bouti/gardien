#!/bin/bash
# Lance Gardien sur AWS (Learner Lab) en UNE commande. Mac (Terminal) ou Windows (Git Bash).
#
#   bash scripts/aws-demarrer.sh                  socle (si besoin) + session EKS + application
#   bash scripts/aws-demarrer.sh --jenkins        + EC2 Jenkins configuré automatiquement
#   bash scripts/aws-demarrer.sh --monitoring     + Prometheus et Grafana dans EKS
#   bash scripts/aws-demarrer.sh --sans-build     réutilise les dernières images déjà dans ECR
#
# APRÈS CHAQUE ESSAI :  bash scripts/aws-arreter.sh   (détruit la session, garde le socle gratuit)
#
# Deux couches Terraform :
#   SOCLE   (infra/terraform/socle)   : VPC, ECR, SQS, DynamoDB, S3, Lambda, SNS, alertes budget.
#                                       Créé une fois, gardé entre les essais : quelques centimes par mois.
#   SESSION (infra/terraform/session) : cluster EKS, 2 nœuds t3.medium, Jenkins (option), Load Balancer.
#                                       ≈ 0,22 $/h (0,27 $/h avec Jenkins) : créée au début de l'essai,
#                                       détruite à la fin.
#
# Learner Lab : tout utilise le rôle LabRole (LabInstanceProfile pour les EC2). Aucune clé AWS dans Git.
# Prérequis : Learner Lab démarré (point vert), identifiants copiés dans ~/.aws/credentials,
#             Docker Desktop lancé, fichier .env rempli (le même que pour les tests locaux).
set -uo pipefail
source "$(dirname "$0")/aws-commun.sh"
cd "$RACINE"

JENKINS=false
MONITORING=0
BUILD=1
while [ $# -gt 0 ]; do
  case "$1" in
    --jenkins) JENKINS=true ;;
    --monitoring) MONITORING=1 ;;
    --sans-build) BUILD=0 ;;
    *) echo "Option inconnue : $1 (options : --jenkins, --monitoring, --sans-build)"; exit 2 ;;
  esac
  shift
done
DEBUT=$(date +%s)

titre "GARDIEN SUR AWS (Learner Lab, région $REGION)"
echo "Durée : 20 à 30 minutes (le cluster EKS seul prend ≈ 12 minutes)."

# --- 1. Vérifications ----------------------------------------------------------------------
etape "1/9  Outils, identifiants du Learner Lab, Docker, .env"
verifier_outils aws terraform kubectl
verifier_identite
[ "$BUILD" -eq 1 ] && { docker version > /dev/null 2>&1 || echec "Docker ne répond pas : lance Docker Desktop (Mac : open -a Docker)"; }
charger_env_terraform
ok ".env lu (secrets passés à Terraform par variables d'environnement, jamais écrits)"

# --- 2. État Terraform + buckets S3 (AWS CLI, voir aws-commun.sh) ----------------------------------
etape "2/9  État Terraform (bucket $ETAT_BUCKET + table $TABLE_VERROUS) et buckets S3 de Gardien"
bucket_pret "$ETAT_BUCKET" versionne
table_verrous_prete
bucket_pret "$BUCKET_FICHIERS"
bucket_pret "$BUCKET_RAPPORTS" non 90
ok "bucket d'état, table de verrous, buckets fichiers et rapports prêts"

# --- 3. Paquets des Lambda ---------------------------------------------------------------------
etape "3/9  Paquets des Lambda (lambdas/build)"
MANQUE=0
for f in notifications import_catalogue expiration rapport incident budget; do
  # paquet absent, ou code modifié depuis (git pull) : on reconstruit
  if [ ! -f "lambdas/build/$f.zip" ] || [ -n "$(find "lambdas/$f" lambdas/commun -name '*.py' -newer "lambdas/build/$f.zip" 2> /dev/null)" ]; then MANQUE=1; fi
done
if [ "$MANQUE" -eq 1 ]; then
  essayer "$PY" lambdas/build.py || echec "construction des Lambda ($PY lambdas/build.py)"
fi
ok "6 paquets prêts"

# --- 4. Couche SOCLE --------------------------------------------------------------------------
etape "4/9  Couche SOCLE (gratuite ou presque, gardée entre les essais)"
tf_init socle
# Garder l'adresse du Load Balancer déjà connue (sinon les Lambda la perdraient)
TF_VAR_adresse_lb=$(tf socle output -raw adresse_lb 2> /dev/null | grep -v -i "warning\|no outputs" || true)
export TF_VAR_adresse_lb
essayer tf socle apply -auto-approve -input=false > "$RENDU/socle.log" 2>&1 \
  || { tail -30 "$RENDU/socle.log"; echec "terraform apply (socle). Journal complet : .aws-rendu/socle.log"; }
grep -E "^Apply complete" "$RENDU/socle.log" | tail -1
REGISTRE=$(tf socle output -raw registre_ecr)
# CSV « magasin-*.csv » déposé dans le bucket fichiers -> Lambda import_catalogue
IMPORT_ARN=$(tf socle output -raw lambda_import_arn)
aws s3api put-bucket-notification-configuration --bucket "$BUCKET_FICHIERS" --notification-configuration \
  "{\"LambdaFunctionConfigurations\":[{\"LambdaFunctionArn\":\"$IMPORT_ARN\",\"Events\":[\"s3:ObjectCreated:*\"],\"Filter\":{\"Key\":{\"FilterRules\":[{\"Name\":\"prefix\",\"Value\":\"magasin-\"},{\"Name\":\"suffix\",\"Value\":\".csv\"}]}}}]}" \
  > /dev/null 2>&1 && ok "S3 → Lambda import_catalogue branché" || avert "notification S3 → import_catalogue non posée (le reste marche)"
for t in budget validations; do
  TOPIC=$(aws sns list-topics --query "Topics[?ends_with(TopicArn, ':$PROJET-$t')].TopicArn | [0]" --output text)
  [ -n "$TOPIC" ] && [ "$TOPIC" != "None" ] || continue
  ATTENTE=$(aws sns list-subscriptions-by-topic --topic-arn "$TOPIC" \
            --query "Subscriptions[?SubscriptionArn=='PendingConfirmation'].Endpoint" --output text)
  if [ -n "$ATTENTE" ]; then
    avert "Emails « $t » : cliquer « Confirm subscription » dans l'email d'AWS (regarder aussi les SPAMS) : $ATTENTE"
  else
    ok "emails « $t » : abonnements confirmés"
  fi
done

# --- 5. Images Docker dans ECR -----------------------------------------------------------------
etape "5/9  Images Docker → Amazon ECR ($REGISTRE)"
if [ "$BUILD" -eq 1 ]; then
  if git rev-parse --short HEAD > /dev/null 2>&1; then
    VERSION=$(git rev-parse --short HEAD)
    [ -n "$(git status --porcelain -- backend frontend 2> /dev/null)" ] && VERSION="$VERSION-$(date +%m%d%H%M)"
  else
    VERSION="v$(date +%Y%m%d%H%M)"
  fi
  essayer sh -c "aws ecr get-login-password --region $REGION | docker login --username AWS --password-stdin $REGISTRE > /dev/null" \
    || echec "connexion à ECR"
  for paire in "gardien-backend:backend" "gardien-web:frontend"; do
    image=${paire%%:*}; dossier=${paire##*:}
    if aws ecr describe-images --repository-name "$image" --image-ids imageTag="$VERSION" > /dev/null 2>&1; then
      ok "$image:$VERSION déjà dans ECR"
      continue
    fi
    # Les nœuds EKS sont des t3 (processeur x86) : sur un Mac M1/M2/M3 on construit quand même en amd64
    echo "Construction de $image:$VERSION (linux/amd64, quelques minutes la première fois)..."
    essayer docker build --platform linux/amd64 -t "$REGISTRE/$image:$VERSION" "./$dossier" > "$RENDU/build-$image.log" 2>&1 \
      || { tail -30 "$RENDU/build-$image.log"; echec "construction de $image"; }
    essayer docker push -q "$REGISTRE/$image:$VERSION" > /dev/null || echec "envoi de $image dans ECR"
    ok "$image:$VERSION envoyée"
  done
else
  VERSION=$(aws ecr describe-images --repository-name gardien-backend \
            --query 'sort_by(imageDetails,&imagePushedAt)[-1].imageTags[0]' --output text 2> /dev/null)
  [ -n "$VERSION" ] && [ "$VERSION" != "None" ] || echec "aucune image dans ECR : relance sans --sans-build"
  ok "réutilisation de la version $VERSION"
fi

# --- 6. Couche SESSION ---------------------------------------------------------------------------
etape "6/9  Couche SESSION : EKS + nœuds$( [ "$JENKINS" = true ] && echo ' + Jenkins') (≈ 15 minutes)"
tf_init session
MON_IP=$(curl -fsS --max-time 10 https://checkip.amazonaws.com 2> /dev/null | tr -d '[:space:]')
if [ -n "$MON_IP" ]; then ACCES="$MON_IP/32"; else ACCES="0.0.0.0/0"; avert "IP publique inconnue : Jenkins ouvert à tous (mot de passe quand même)"; fi
[ "$JENKINS" = true ] && [ -z "${GITHUB_TOKEN:-}" ] && avert "GITHUB_TOKEN vide : Jenkins ne pourra lire le dépôt que s'il est PUBLIC (voir DEPLOIEMENT.md)"
export TF_VAR_github_token="${GITHUB_TOKEN:-}"
essayer tf session apply -auto-approve -input=false \
  -var "etat_bucket=$ETAT_BUCKET" -var "avec_jenkins=$JENKINS" -var "acces_jenkins=$ACCES" \
  > "$RENDU/session.log" 2>&1 \
  || { tail -30 "$RENDU/session.log"; echec "terraform apply (session). Journal complet : .aws-rendu/session.log
  Relancer la même commande reprend là où ça s'est arrêté."; }
grep -E "^Apply complete" "$RENDU/session.log" | tail -1

# --- 7. kubectl vers EKS ---------------------------------------------------------------------
etape "7/9  kubectl → cluster $CLUSTER (fichier .aws-rendu/kubeconfig, Minikube n'est pas touché)"
aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION" --kubeconfig "$KUBECONFIG" > /dev/null || echec "update-kubeconfig"
kubectl wait --for=condition=Ready nodes --all --timeout=600s > /dev/null || echec "les nœuds ne sont pas prêts (kubectl get nodes)"
kubectl get nodes -o custom-columns=NOEUD:.metadata.name,TYPE:.metadata.labels.node\\.kubernetes\\.io/instance-type,ZONE:.metadata.labels.topology\\.kubernetes\\.io/zone

# --- 8. Application Gardien ---------------------------------------------------------------------
etape "8/9  Application Gardien (namespace $NAMESPACE)"
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f - > /dev/null
DEJA_DEPLOYE=0
kubectl get deployment api -n "$NAMESPACE" > /dev/null 2>&1 && DEJA_DEPLOYE=1

# Secret de l'application à partir du .env (sans les réglages propres au PC : *_ENDPOINT, PUBLIC_URL)
grep -E '^[A-Za-z_][A-Za-z0-9_]*=' .env | tr -d '\r' | grep -v -E '^(SQS_ENDPOINT|DYNAMODB_ENDPOINT|AWS_ENDPOINT_URL|PUBLIC_URL)=' > "$RENDU/env-aws"
kubectl create secret generic gardien-secrets -n "$NAMESPACE" --from-env-file="$RENDU/env-aws" --dry-run=client -o yaml \
  | kubectl apply -f - > /dev/null || { rm -f "$RENDU/env-aws"; echec "Secret gardien-secrets"; }
rm -f "$RENDU/env-aws"
if ! kubectl get secret gardien-db -n "$NAMESPACE" > /dev/null 2>&1; then
  MDP=$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)
  kubectl create secret generic gardien-db -n "$NAMESPACE" --from-literal=POSTGRES_PASSWORD="$MDP" > /dev/null
fi
ok "secrets créés (jamais dans Git)"

# Overlay aws rempli dans une copie (.aws-rendu/k8s) : k8s/ ne change pas, rien à commiter
LB=$(kubectl get svc web -n "$NAMESPACE" -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2> /dev/null || true)
rm -rf "$RENDU/k8s" && cp -R k8s "$RENDU/k8s"
sed -i.bak -e "s/COMPTE/$COMPTE/g" -e "s/\"VERSION\"/\"$VERSION\"/g" -e "s/ADRESSE-DU-LB/${LB:-ADRESSE-DU-LB}/g" \
  "$RENDU/k8s/overlays/aws/kustomization.yaml" && rm -f "$RENDU/k8s/overlays/aws/kustomization.yaml.bak"
kubectl apply -k "$RENDU/k8s/overlays/aws" > /dev/null || echec "kubectl apply -k (overlay aws)"
# Relance : l'api et le worker relisent le .env (Secret) seulement au démarrage
[ "$DEJA_DEPLOYE" -eq 1 ] && kubectl rollout restart deployment/api deployment/worker -n "$NAMESPACE" > /dev/null && ok "api et worker redémarrés (nouveau .env)"
for objet in statefulset/postgres deployment/api deployment/worker deployment/web; do
  kubectl rollout status "$objet" -n "$NAMESPACE" --timeout=420s > /dev/null \
    || { kubectl get pods -n "$NAMESPACE"; echec "$objet n'est pas prêt. Diagnostic : export KUBECONFIG=$KUBECONFIG ; kubectl describe pod -n $NAMESPACE <nom>"; }
  ok "$objet"
done

# --- 9. Load Balancer, adresse publique, vérification ----------------------------------------------
etape "9/9  Load Balancer et adresse publique"
for i in $(seq 1 60); do
  LB=$(kubectl get svc web -n "$NAMESPACE" -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2> /dev/null)
  [ -n "$LB" ] && break
  sleep 5
done
[ -n "$LB" ] || echec "le Load Balancer n'a pas d'adresse (kubectl describe svc web -n $NAMESPACE)"
ok "http://$LB"
ACTUELLE=$(kubectl get configmap gardien-config -n "$NAMESPACE" -o jsonpath='{.data.PUBLIC_URL}')
if [ "$ACTUELLE" != "http://$LB" ]; then
  # Liens de validation (QR code) : l'API doit connaître sa vraie adresse
  kubectl patch configmap gardien-config -n "$NAMESPACE" --type merge -p "{\"data\":{\"PUBLIC_URL\":\"http://$LB\"}}" > /dev/null
  kubectl rollout restart deployment/api deployment/worker -n "$NAMESPACE" > /dev/null
  kubectl rollout status deployment/api -n "$NAMESPACE" --timeout=300s > /dev/null
fi
if [ "${TF_VAR_adresse_lb:-}" != "$LB" ]; then
  echo "Les Lambda (expiration, rapport, incident) reçoivent la nouvelle adresse..."
  export TF_VAR_adresse_lb=$LB
  essayer tf socle apply -auto-approve -input=false > "$RENDU/socle-lb.log" 2>&1 || avert "socle : adresse du LB non mise à jour (.aws-rendu/socle-lb.log)"
fi

echo "Attente du DNS du Load Balancer (2 à 5 minutes la première fois)..."
SANTE=KO
for i in $(seq 1 60); do
  curl -fsS --max-time 5 "http://$LB/api/sante" > /dev/null 2>&1 && { SANTE=OK; break; }
  sleep 10
done
[ "$SANTE" = OK ] && ok "/api/sante répond" || avert "/api/sante ne répond pas encore : réessaie dans quelques minutes"

# --- Option : Prometheus + Grafana -------------------------------------------------------------
if [ "$MONITORING" -eq 1 ]; then
  etape "Option : Prometheus et Grafana (Helm, ≈ 5 minutes)"
  if command -v helm > /dev/null 2>&1; then
    kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f - > /dev/null
    if ! kubectl get secret grafana-admin -n monitoring > /dev/null 2>&1; then
      kubectl create secret generic grafana-admin -n monitoring --from-literal=admin-user=admin \
        --from-literal=admin-password="$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 16)" > /dev/null
    fi
    essayer helm upgrade --install monitoring oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack \
      -n monitoring -f k8s/monitoring/values.yaml \
      --set prometheus.prometheusSpec.storageSpec.volumeClaimTemplate.spec.storageClassName=gp3 \
      --set grafana.persistence.storageClassName=gp3 \
      --wait --timeout 15m > "$RENDU/monitoring.log" 2>&1 \
      && kubectl apply -f k8s/monitoring/servicemonitor.yaml -f k8s/monitoring/prometheusrule.yaml > /dev/null \
      && ok "Prometheus + Grafana installés" || avert "monitoring non installé (.aws-rendu/monitoring.log) : l'application marche quand même"
  else
    avert "helm absent (Mac : brew install helm) : monitoring ignoré"
  fi
fi

# --- Résumé ----------------------------------------------------------------------------------------
titre "GARDIEN TOURNE SUR AWS  ($(( ($(date +%s) - DEBUT) / 60 )) min)"
echo "Site            : http://$LB"
echo "Version images  : $VERSION"
echo "Coût session    : $(tf session output -raw cout_par_heure 2> /dev/null) + Load Balancer 0,025 \$/h + disque 1 Go"
if [ "$JENKINS" = true ]; then
  echo "Jenkins         : $(tf session output -raw jenkins_adresse)   (utilisateur admin, prêt 5 à 8 min après la création de l'EC2)"
  echo "Mot de passe    : bash scripts/aws-etat.sh --jenkins   (affiché seulement sur ton écran, pas dans une capture !)"
fi
if [ "$MONITORING" -eq 1 ] && command -v helm > /dev/null 2>&1; then
  echo "Grafana         : export KUBECONFIG=$KUBECONFIG ; kubectl port-forward -n monitoring svc/monitoring-grafana 3001:80  → http://localhost:3001"
fi
echo "kubectl         : export KUBECONFIG=$KUBECONFIG"
echo
echo "Budget :"
estimation_budget
echo
printf '\033[1;33m%s\033[0m\n' "À LA FIN DE L'ESSAI (sinon ≈ 5 \$ par jour) :   bash scripts/aws-arreter.sh"
ouvrir "http://$LB"
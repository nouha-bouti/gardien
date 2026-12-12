#!/bin/bash
# Lance Gardien sur AWS (Learner Lab) en UNE commande. Mac (Terminal) ou Windows (Git Bash).
#
#   bash scripts/aws-demarrer.sh                  socle (si besoin) + session EKS + Jenkins ; c'est JENKINS qui
#                                                 teste, construit et déploie l'application, puis la redéploie
#                                                 à chaque push sur la branche Git en cours (vérifiée toutes les 2 min)
#   bash scripts/aws-demarrer.sh --monitoring     + Prometheus et Grafana dans EKS
#
# APRÈS CHAQUE ESSAI :  bash scripts/aws-arreter.sh   (détruit la session, garde le socle gratuit)
#
# Deux couches Terraform :
#   SOCLE   (infra/terraform/socle)   : VPC, ECR, SQS, DynamoDB, S3, Lambda, SNS, alertes budget.
#                                       Créé une fois, gardé entre les essais : quelques centimes par mois.
#   SESSION (infra/terraform/session) : cluster EKS, 2 nœuds t3.medium, EC2 Jenkins, Load Balancer.
#                                       ≈ 0,27 $/h : créée au début de l'essai, détruite à la fin.
#
# Qui déploie l'application ? JENKINS, toujours.
#   Ce script crée l'infrastructure (Terraform) et prépare la PLATEFORME dans EKS (namespace, Secrets du .env,
#   StorageClass, droits de Jenkins), puis lance le premier build Jenkins et attend :
#   Jenkins fait tests -> images -> Trivy -> ECR -> déploiement EKS. Ensuite, chaque push relance Jenkins tout seul.
#
# Learner Lab : tout utilise le rôle LabRole (LabInstanceProfile pour les EC2). Aucune clé AWS dans Git.
# Prérequis : Learner Lab démarré (point vert), identifiants copiés dans ~/.aws/credentials,
#             fichier .env rempli (le même que pour les tests locaux),
#             branche Git en cours poussée sur GitHub (Jenkins lit le code sur GitHub). Docker n'est pas nécessaire.
set -uo pipefail
source "$(dirname "$0")/aws-commun.sh"
cd "$RACINE"

MONITORING=0
while [ $# -gt 0 ]; do
  case "$1" in
    --monitoring) MONITORING=1 ;;
    --jenkins|--sans-build) avert "option $1 inutile : Jenkins est toujours créé, c'est lui qui construit et déploie" ;;
    *) echo "Option inconnue : $1 (option : --monitoring)"; exit 2 ;;
  esac
  shift
done
DEBUT=$(date +%s)

titre "GARDIEN SUR AWS (Learner Lab, région $REGION)"
echo "Durée : 40 à 50 minutes (cluster EKS ≈ 12 minutes, premier build Jenkins 15 à 20 minutes)."

# --- 1. Vérifications ----------------------------------------------------------------------
etape "1/9  Outils, identifiants du Learner Lab, .env"
verifier_outils aws terraform kubectl git
verifier_identite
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

# --- 5. Branche Git suivie par Jenkins -----------------------------------------------------------
etape "5/9  Branche Git que Jenkins va surveiller (il lit le code sur GitHub, pas sur ce PC)"
BRANCHE=$(git rev-parse --abbrev-ref HEAD 2> /dev/null || echo main)
[ -n "$BRANCHE" ] && [ "$BRANCHE" != "HEAD" ] || BRANCHE=main
if LIGNE=$(git ls-remote --heads origin "$BRANCHE" 2> /dev/null); then
  [ -n "$LIGNE" ] || echec "la branche $BRANCHE n'est pas sur GitHub (Jenkins lit GitHub) : git push -u origin $BRANCHE"
  DISTANT=${LIGNE%%[[:space:]]*}
  if [ "$DISTANT" = "$(git rev-parse HEAD)" ]; then
    ok "Jenkins suivra la branche $BRANCHE (à jour sur GitHub)"
  else
    avert "Jenkins construira le dernier commit POUSSÉ de $BRANCHE (${DISTANT:0:7}), pas ton code local : git push"
  fi
else
  avert "branche $BRANCHE non vérifiée sur GitHub (git ls-remote a échoué) : Jenkins la suivra quand même"
fi

# --- 6. Couche SESSION ---------------------------------------------------------------------------
etape "6/9  Couche SESSION : EKS + nœuds + Jenkins (≈ 15 minutes)"
tf_init session
MON_IP=$(curl -fsS --max-time 10 https://checkip.amazonaws.com 2> /dev/null | tr -d '[:space:]')
if [ -n "$MON_IP" ]; then ACCES="$MON_IP/32"; else ACCES="0.0.0.0/0"; avert "IP publique inconnue : Jenkins ouvert à tous (mot de passe quand même)"; fi
[ -z "${GITHUB_TOKEN:-}" ] && avert "GITHUB_TOKEN vide : Jenkins ne pourra lire le dépôt que s'il est PUBLIC (voir DEPLOIEMENT.md)"
export TF_VAR_github_token="${GITHUB_TOKEN:-}"
essayer tf session apply -auto-approve -input=false \
  -var "etat_bucket=$ETAT_BUCKET" -var "avec_jenkins=true" -var "acces_jenkins=$ACCES" -var "branche_git=$BRANCHE" \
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
etape "8/9  Application Gardien (namespace $NAMESPACE) : déployée par Jenkins"
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f - > /dev/null
DEJA_DEPLOYE=0
kubectl get deployment api -n "$NAMESPACE" > /dev/null 2>&1 && DEJA_DEPLOYE=1

# Plateforme (droits d'administrateur) : namespace, StorageClass gp3, droits de Jenkins
kubectl apply -k k8s/overlays/aws-plateforme > /dev/null || echec "kubectl apply -k (overlay aws-plateforme)"

# Secret de l'application à partir du .env (sans les réglages propres au PC : *_ENDPOINT, PUBLIC_URL)
grep -E '^[A-Za-z_][A-Za-z0-9_]*=' .env | tr -d '\r' | grep -v -E '^(SQS_ENDPOINT|DYNAMODB_ENDPOINT|AWS_ENDPOINT_URL|PUBLIC_URL)=' > "$RENDU/env-aws"
kubectl create secret generic gardien-secrets -n "$NAMESPACE" --from-env-file="$RENDU/env-aws" --dry-run=client -o yaml \
  | kubectl apply -f - > /dev/null || { rm -f "$RENDU/env-aws"; echec "Secret gardien-secrets"; }
rm -f "$RENDU/env-aws"
if ! kubectl get secret gardien-db -n "$NAMESPACE" > /dev/null 2>&1; then
  MDP=$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)
  kubectl create secret generic gardien-db -n "$NAMESPACE" --from-literal=POSTGRES_PASSWORD="$MDP" > /dev/null
fi
ok "plateforme prête : namespace, StorageClass gp3, droits de Jenkins, secrets (jamais dans Git)"

# ---- L'application est déployée par JENKINS (premier build lancé ici, les suivants à chaque push) ----
URL_JENKINS=$(tf session output -raw jenkins_adresse 2> /dev/null)
MDP_JENKINS=$(tf session output -raw jenkins_mot_de_passe 2> /dev/null)
[ -n "$URL_JENKINS" ] && [ -n "$MDP_JENKINS" ] || echec "adresse ou mot de passe de Jenkins introuvable (terraform output, couche session)"
COOKIES="$RENDU/jenkins-cookies"
# API de Jenkins (-g : les [ ] des URL ne sont pas des motifs de curl)
jenkins_api() { curl -fsS -g --max-time 20 -u "admin:$MDP_JENKINS" -b "$COOKIES" -c "$COOKIES" "$@"; }
jenkins_lancer() {
  local rep crumb champ
  rm -f "$COOKIES"
  rep=$(jenkins_api "$URL_JENKINS/crumbIssuer/api/json") || return 1
  crumb=$(printf '%s' "$rep" | sed -n 's/.*"crumb" *: *"\([^"]*\)".*/\1/p')
  champ=$(printf '%s' "$rep" | sed -n 's/.*"crumbRequestField" *: *"\([^"]*\)".*/\1/p')
  [ -n "$crumb" ] && [ -n "$champ" ] || return 1
  # job déjà paramétré (builds précédents) : buildWithParameters ; tout premier build : build
  jenkins_api -X POST -H "$champ: $crumb" "$URL_JENKINS/job/gardien/buildWithParameters?CIBLE=aws" > /dev/null 2>&1 \
    || jenkins_api -X POST -H "$champ: $crumb" "$URL_JENKINS/job/gardien/build" > /dev/null
}

echo "Attente de Jenkins ($URL_JENKINS) : installation sur l'EC2, 5 à 10 minutes..."
for i in $(seq 1 90); do
  jenkins_api "$URL_JENKINS/job/gardien/api/json?tree=name" > /dev/null 2>&1 && break
  sleep 10
done
jenkins_api "$URL_JENKINS/job/gardien/api/json?tree=name" > /dev/null 2>&1 \
  || echec "Jenkins ne répond pas sur $URL_JENKINS (ton IP a changé ? relance la même commande)"
ok "Jenkins prêt, job gardien présent"

if [ "$DEJA_DEPLOYE" -eq 1 ]; then
  # Jenkins neuf (aucun build) : un premier build active la surveillance de Git (triggers du Jenkinsfile)
  if jenkins_api "$URL_JENKINS/job/gardien/api/json?tree=lastBuild[number]" 2> /dev/null | grep -q -E '"lastBuild" *: *null'; then
    jenkins_lancer && ok "premier build Jenkins lancé (il active la surveillance de Git) : $URL_JENKINS/job/gardien/"
  fi
  ok "application déjà dans EKS : Jenkins la redéploiera à chaque push"
else
  echo "Premier déploiement par Jenkins : tests -> images -> Trivy -> ECR -> EKS (15 à 20 minutes)."
  echo "Suivre le build en direct : $URL_JENKINS/job/gardien/   (mot de passe : bash scripts/aws-etat.sh --jenkins)"
  DECLENCHE="" ESSAIS=0 DERNIER="" DEBUT_ATTENTE=$(date +%s)
  while ! kubectl get deployment api -n "$NAMESPACE" > /dev/null 2>&1; do
    [ $(( $(date +%s) - DEBUT_ATTENTE )) -lt 2700 ] \
      || echec "Jenkins n'a pas déployé Gardien en 45 minutes. Journal : $URL_JENKINS/job/gardien/lastBuild/console"
    ETAT=$(jenkins_api "$URL_JENKINS/job/gardien/api/json?tree=inQueue,lastBuild[number,building,result]" 2> /dev/null || true)
    NUM=$(printf '%s' "$ETAT" | sed -n 's/.*"number" *: *\([0-9]*\).*/\1/p'); NUM=${NUM:-0}
    RES=$(printf '%s' "$ETAT" | sed -n 's/.*"result" *: *"\([A-Z_]*\)".*/\1/p')
    if [ -n "$ETAT" ] && ! printf '%s' "$ETAT" | grep -q -E '"(inQueue|building)" *: *true'; then
      if [ -z "$DECLENCHE" ]; then
        # Jenkins ne fait rien : on lance le build (une seule fois)
        if jenkins_lancer; then
          DECLENCHE=$NUM
          ok "build Jenkins lancé"
        else
          ESSAIS=$((ESSAIS + 1))
          [ "$ESSAIS" -lt 5 ] || echec "impossible de lancer le build Jenkins : ouvre $URL_JENKINS/job/gardien/ et clique « Build Now »"
        fi
      elif [ "$NUM" -gt "$DECLENCHE" ]; then
        kubectl get deployment api -n "$NAMESPACE" > /dev/null 2>&1 && continue   # déployé entre-temps
        echec "le build Jenkins n°$NUM est terminé (${RES:-?}) sans déployer Gardien. Journal : $URL_JENKINS/job/gardien/$NUM/console"
      fi
    elif [ "$NUM" != "$DERNIER" ] && printf '%s' "$ETAT" | grep -q -E '"building" *: *true'; then
      DERNIER=$NUM
      echo "  build n°$NUM en cours : $URL_JENKINS/job/gardien/$NUM/console"
    fi
    sleep 15
  done
  ok "Jenkins a créé l'application dans EKS"
fi
rm -f "$COOKIES"
# Relance : l'api et le worker relisent le .env (Secret) seulement au démarrage
[ "$DEJA_DEPLOYE" -eq 1 ] && kubectl rollout restart deployment/api deployment/worker -n "$NAMESPACE" > /dev/null && ok "api et worker redémarrés (nouveau .env)"
for objet in statefulset/postgres deployment/api deployment/worker deployment/web; do
  kubectl rollout status "$objet" -n "$NAMESPACE" --timeout=420s > /dev/null \
    || { kubectl get pods -n "$NAMESPACE"; echec "$objet n'est pas prêt. Diagnostic : export KUBECONFIG=$KUBECONFIG ; kubectl describe pod -n $NAMESPACE <nom>"; }
  ok "$objet"
done
VERSION=$(kubectl get deployment api -n "$NAMESPACE" -o jsonpath='{.spec.template.spec.containers[0].image}')
VERSION=${VERSION##*:}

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
echo "Jenkins         : $(tf session output -raw jenkins_adresse)   (utilisateur admin)"
echo "Mot de passe    : bash scripts/aws-etat.sh --jenkins   (affiché seulement sur ton écran, pas dans une capture !)"
echo "CI/CD           : chaque push sur la branche « $BRANCHE » relance Jenkins (Git vérifié toutes les 2 min) :"
echo "                  tests -> images -> Trivy -> ECR -> déploiement EKS, retour arrière si échec"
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
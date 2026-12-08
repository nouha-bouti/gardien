#!/bin/bash
# Fonctions communes aux scripts AWS de Gardien (aws-demarrer.sh, aws-arreter.sh, aws-etat.sh, cleanup.sh).
# Ce fichier ne se lance pas seul : les autres scripts le chargent avec « source ».
#
# Learner Lab : un seul rôle utilisable, LabRole (+ LabInstanceProfile pour les EC2, clé SSH vockey).
# Aucune clé AWS n'est écrite dans les fichiers du projet : les identifiants du Learner Lab
# sont dans ~/.aws/credentials (copiés depuis « AWS Details > AWS CLI : Show »), sur le PC seulement.

REGION=us-east-1          # seule région autorisée dans le Learner Lab
PROJET=gardien
TABLE_VERROUS=gardien-tf-verrous
CLUSTER=gardien-eks
NAMESPACE=gardien

RACINE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RENDU="$RACINE/.aws-rendu"           # fichiers générés (ignorés par Git)
mkdir -p "$RENDU"
# kubectl pour AWS dans un fichier à part : le contexte Minikube du PC n'est jamais touché
export KUBECONFIG="$RENDU/kubeconfig"
export AWS_DEFAULT_REGION=$REGION AWS_REGION=$REGION
export AWS_PAGER=""
# Les scripts locaux utilisent le profil « localstack » : ici on veut le VRAI AWS
if [ "${AWS_PROFILE:-}" = "localstack" ]; then unset AWS_PROFILE; fi
unset AWS_ENDPOINT_URL

# Python : celui du projet (.venv) s'il existe, sinon python3 (Mac) ou python (Windows)
if [ -x "$RACINE/.venv/bin/python" ]; then PY="$RACINE/.venv/bin/python"
elif [ -x "$RACINE/.venv/Scripts/python.exe" ]; then PY="$RACINE/.venv/Scripts/python.exe"
elif python3 -c "" > /dev/null 2>&1; then PY=python3
else PY=python; fi

titre() { printf '\n\033[1;35m################  %s  ################\033[0m\n' "$*"; }
etape() { printf '\n\033[36m==> %s\033[0m\n' "$*"; }
ok()    { printf '\033[32m  OK  %s\033[0m\n' "$*"; }
avert() { printf '\033[33m  !!  %s\033[0m\n' "$*"; }
echec() { printf '\033[31mÉCHEC : %s\033[0m\n' "$*"; exit 1; }

# Réessaie une commande jusqu'à 3 fois (connexion lente, API AWS occupée)
essayer() {
  local n
  for n in 1 2 3; do
    "$@" && return 0
    avert "échec ($n/3) : $* — nouvel essai dans 15 s"
    sleep 15
  done
  return 1
}

# Ouvre une adresse dans le navigateur (Mac, Windows Git Bash, Linux)
ouvrir() {
  case "$(uname -s)" in
    Darwin) open "$1" ;;
    MINGW*|MSYS*|CYGWIN*) start "" "$1" ;;
    *) xdg-open "$1" > /dev/null 2>&1 || true ;;
  esac
}

# Outils nécessaires
verifier_outils() {
  local manque=""
  for outil in "$@"; do command -v "$outil" > /dev/null || manque="$manque $outil"; done
  if [ -n "$manque" ]; then
    if [ "$(uname -s)" = "Darwin" ]; then
      echec "outils manquants :$manque  →  brew install awscli terraform kubectl helm"
    else
      echec "outils manquants :$manque  →  voir DEPLOIEMENT.md (installation des outils)"
    fi
  fi
}

# Identifiants du Learner Lab : vérifie qu'ils sont là, valides, et que ce n'est pas LocalStack
verifier_identite() {
  local arn
  arn=$(aws sts get-caller-identity --query Arn --output text 2> /dev/null) || echec "pas d'identifiants AWS valides.
  1. Learner Lab : Start Lab, attendre le point VERT
  2. AWS Details > AWS CLI : Show  → copier le bloc [default]
  3. Le coller dans ~/.aws/credentials (remplacer l'ancien : il change à CHAQUE session)
     Mac : nano ~/.aws/credentials     Windows : notepad %USERPROFILE%\\.aws\\credentials"
  COMPTE=$(aws sts get-caller-identity --query Account --output text)
  [ "$COMPTE" = "000000000000" ] && echec "ce sont les identifiants de LocalStack, pas du Learner Lab (unset AWS_PROFILE)"
  case "$arn" in
    *voclabs*|*LabRole*|*vocstartsoft*) ok "Learner Lab : compte $COMPTE ($arn)" ;;
    *) avert "identité inattendue ($arn) : ce n'est peut-être pas le Learner Lab" ;;
  esac
  ETAT_BUCKET="$PROJET-tfstate-$COMPTE"
  BUCKET_FICHIERS="$PROJET-fichiers-$COMPTE"
  BUCKET_RAPPORTS="$PROJET-rapports-$COMPTE"
  export ETAT_BUCKET COMPTE BUCKET_FICHIERS BUCKET_RAPPORTS
}

# --- Buckets S3 et table de verrous, créés avec l'AWS CLI -------------------------------------
# Le Learner Lab a une règle d'organisation (SCP) qui interdit s3:GetBucketObjectLockConfiguration.
# La ressource Terraform aws_s3_bucket lit toujours ce réglage : elle échoue (AccessDenied).
# On crée donc les buckets ici ; Terraform n'utilise que leurs noms.

# bucket_pret NOM [versionne] [expiration_jours]
bucket_pret() {
  local nom=$1 versionne=${2:-non} jours=${3:-0}
  if ! aws s3api head-bucket --bucket "$nom" > /dev/null 2>&1; then
    aws s3api create-bucket --bucket "$nom" > /dev/null || echec "création du bucket $nom"
    aws s3api wait bucket-exists --bucket "$nom"
  fi
  aws s3api put-public-access-block --bucket "$nom" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true > /dev/null 2>&1 \
    || avert "$nom : blocage de l'accès public non appliqué (le compte bloque déjà l'accès public par défaut)"
  aws s3api put-bucket-encryption --bucket "$nom" --server-side-encryption-configuration \
    '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}' > /dev/null 2>&1 \
    || avert "$nom : chiffrement non réglé (S3 chiffre déjà par défaut en AES256)"
  if [ "$versionne" = "versionne" ]; then
    aws s3api put-bucket-versioning --bucket "$nom" --versioning-configuration Status=Enabled > /dev/null 2>&1 \
      || avert "$nom : versionnement non activé"
  fi
  if [ "$jours" -gt 0 ]; then
    aws s3api put-bucket-lifecycle-configuration --bucket "$nom" --lifecycle-configuration \
      "{\"Rules\":[{\"ID\":\"effacer-apres-$jours-jours\",\"Status\":\"Enabled\",\"Filter\":{},\"Expiration\":{\"Days\":$jours}}]}" > /dev/null 2>&1 \
      || avert "$nom : règle d'expiration non appliquée"
  fi
}

# Vide (toutes les versions) puis supprime un bucket
supprimer_bucket() {
  local nom=$1 genre
  aws s3api head-bucket --bucket "$nom" > /dev/null 2>&1 || return 0
  aws s3 rm "s3://$nom" --recursive > /dev/null 2>&1
  for genre in Versions DeleteMarkers; do
    aws s3api list-object-versions --bucket "$nom" \
      --query "{Objects: $genre[].{Key:Key,VersionId:VersionId}}" --output json > "$RENDU/versions.json" 2> /dev/null
    grep -q '"Key"' "$RENDU/versions.json" && aws s3api delete-objects --bucket "$nom" --delete "file://$RENDU/versions.json" > /dev/null
  done
  aws s3api delete-bucket --bucket "$nom" && ok "bucket $nom supprimé"
}

table_verrous_prete() {
  if ! aws dynamodb describe-table --table-name "$TABLE_VERROUS" > /dev/null 2>&1; then
    aws dynamodb create-table --table-name "$TABLE_VERROUS" --billing-mode PAY_PER_REQUEST \
      --attribute-definitions AttributeName=LockID,AttributeType=S --key-schema AttributeName=LockID,KeyType=HASH \
      --tags Key=Projet,Value=$PROJET > /dev/null || echec "création de la table $TABLE_VERROUS"
    aws dynamodb wait table-exists --table-name "$TABLE_VERROUS"
  fi
}

# terraform init avec l'état dans S3 (couche = socle ou session)
tf_init() {
  local couche=$1
  terraform -chdir="$RACINE/infra/terraform/$couche" init -input=false -reconfigure \
    -backend-config="bucket=$ETAT_BUCKET" \
    -backend-config="key=$PROJET/$couche.tfstate" \
    -backend-config="region=$REGION" \
    -backend-config="dynamodb_table=$TABLE_VERROUS" \
    -backend-config="encrypt=true" > "$RENDU/init-$couche.log" 2>&1 \
    || { tail -20 "$RENDU/init-$couche.log"; echec "terraform init ($couche)"; }
}

tf() { local couche=$1; shift; terraform -chdir="$RACINE/infra/terraform/$couche" "$@"; }

# Valeur d'une ligne du .env (sans \r de Windows, sans guillemets)
valeur_env() {
  [ -f "$RACINE/.env" ] || return 0
  grep -E "^$1=" "$RACINE/.env" | tail -1 | cut -d= -f2- | tr -d '\r' | sed -e 's/^"//' -e 's/"$//'
}

# Variables Terraform du socle venant du .env (secrets : jamais écrits dans un fichier)
charger_env_terraform() {
  [ -f "$RACINE/.env" ] || echec "fichier .env introuvable (cp .env.exemple .env puis le remplir)"
  TF_VAR_interne_token=$(valeur_env INTERNE_TOKEN)
  [ -n "$TF_VAR_interne_token" ] || echec "INTERNE_TOKEN est vide dans .env"
  local mode; mode=$(valeur_env EMAIL_MODE)
  TF_VAR_email_mode=${mode:-console}
  TF_VAR_email_expediteur=$(valeur_env EMAIL_EXPEDITEUR)
  TF_VAR_email_mot_de_passe=$(valeur_env EMAIL_MOT_DE_PASSE)
  TF_VAR_email_manager=$(valeur_env EMAIL_MANAGER)
  export TF_VAR_email_manager TF_VAR_interne_token TF_VAR_email_mode TF_VAR_email_expediteur TF_VAR_email_mot_de_passe
}

# Le cluster de la session existe-t-il ?
cluster_existe() { aws eks describe-cluster --name "$CLUSTER" --query cluster.status --output text > /dev/null 2>&1; }

# Ce qui coûte encore (affiché à la fin de chaque script)
ce_qui_coute() {
  echo "- Clusters EKS            : $(aws eks list-clusters --query 'join(`, `, clusters)' --output text)"
  echo "- EC2 en marche           : $(aws ec2 describe-instances --filters Name=instance-state-name,Values=running,pending --query 'length(Reservations[].Instances[])' --output text)"
  echo "- Load Balancers          : $(aws elb describe-load-balancers --query 'length(LoadBalancerDescriptions)' --output text) classique(s), $(aws elbv2 describe-load-balancers --query 'length(LoadBalancers)' --output text 2> /dev/null || echo 0) ALB/NLB"
  echo "- Disques EBS non utilisés : $(aws ec2 describe-volumes --filters Name=status,Values=available --query 'length(Volumes)' --output text)"
  echo "- NAT Gateways            : $(aws ec2 describe-nat-gateways --filter Name=state,Values=available,pending --query 'length(NatGateways)' --output text)"
  echo "- Adresses IP fixes       : $(aws ec2 describe-addresses --query 'length(Addresses)' --output text)"
}

# Estimation du budget par la Lambda « gardien-budget » (sans rien modifier)
estimation_budget() {
  aws lambda invoke --function-name "$PROJET-budget" --cli-binary-format raw-in-base64-out \
    --payload '{"action":"etat"}' "$RENDU/budget.json" > /dev/null 2>&1 || { echo "(Lambda budget pas encore créée)"; return 0; }
  "$PY" - "$RENDU/budget.json" <<'PY' 2> /dev/null || cat "$RENDU/budget.json"
import json, sys
d = json.load(open(sys.argv[1]))
total, budget, taux = d.get("total_estime", 0), d.get("budget", 50), d.get("taux_horaire", 0)
print(f"  Consommé (estimation) : {total} $ sur {budget} $   (reste ≈ {budget - total:.2f} $)")
print(f"  Coût en ce moment     : {taux:.3f} $/h" + (f"  → encore ≈ {(budget - total) / taux:.0f} h à ce rythme" if taux > 0.01 else ""))
for l in d.get("detail", []):
    print(f"    - {l['ressource']} : {l['dollars_par_heure']} $/h")
if d.get("emails_confirmes"):
    print("  Emails des alertes :")
    for e in d["emails_confirmes"]:
        print(f"    - {e}")
PY
}

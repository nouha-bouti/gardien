#!/bin/bash
# Terraform contre LocalStack — version macOS / Linux de terraform-local.ps1.
# Crée sur le PC, à 0 $, les mêmes services qu'AWS (SQS, DynamoDB, S3, 5 Lambda, EventBridge, SNS, alarmes)
# avec le module infra/terraform/modules/services.
#
#   bash scripts/terraform-local.sh              build des Lambda + init + apply + test de la chaîne d'alerte
#   bash scripts/terraform-local.sh --detruire   terraform destroy
#
# Prérequis : Terraform (brew install terraform), LocalStack démarré (docker compose up -d localstack),
# profil AWS CLI « localstack ». Les ressources s'appellent gardien-tf-* : elles ne gênent pas celles de init.sh.
set -uo pipefail
cd "$(dirname "$0")/.."
DOSSIER=infra/terraform/local

etape()    { printf '\n\033[36m==> %s\033[0m\n' "$*"; }
echec()    { printf '\033[31mÉCHEC : %s\033[0m\n' "$*"; exit 1; }
verifier() { [ "$1" -eq 0 ] || echec "$2"; }

etape "Vérifications"
command -v terraform > /dev/null || echec "Terraform n'est pas installé (brew install terraform)"
command -v aws > /dev/null || echec "AWS CLI n'est pas installé (brew install awscli)"
PYTHON=$(command -v python3 || command -v python) || echec "Python 3 n'est pas installé"
terraform version | head -1
aws --profile localstack sts get-caller-identity --output text > /dev/null 2>&1
verifier $? "LocalStack ne répond pas : docker compose up -d localstack (et le profil AWS CLI « localstack »)"

# Le jeton interne vient du .env, passé à Terraform par une variable d'environnement
LIGNE=$(grep -E '^[[:space:]]*INTERNE_TOKEN[[:space:]]*=' .env 2> /dev/null | head -1)
[ -n "$LIGNE" ] && export TF_VAR_interne_token="$(echo "${LIGNE#*=}" | tr -d '[:space:]')"

if [ "${1:-}" = "--detruire" ]; then
  etape "terraform destroy (LocalStack)"
  terraform -chdir="$DOSSIER" destroy -auto-approve
  verifier $? "terraform destroy"
  exit 0
fi

etape "Paquets des Lambda ($PYTHON lambdas/build.py)"
"$PYTHON" lambdas/build.py
verifier $? "construction des .zip des Lambda"

etape "terraform init"
terraform -chdir="$DOSSIER" init -input=false
verifier $? "terraform init"

etape "terraform validate"
terraform -chdir="$DOSSIER" validate
verifier $? "terraform validate"

etape "terraform plan + apply (1 à 3 minutes : LocalStack prépare les Lambda)"
terraform -chdir="$DOSSIER" apply -auto-approve -input=false
verifier $? "terraform apply"

etape "Test : alerte SNS -> Lambda gardien-tf-incident -> DynamoDB + S3"
TOPIC=$(aws --profile localstack sns list-topics --query "Topics[?ends_with(TopicArn, ':gardien-tf-alertes')].TopicArn" --output text)
aws --profile localstack sns publish --topic-arn "$TOPIC" --message "Test Terraform : CPU 95 %" > /dev/null
verifier $? "sns publish"
N=0
for i in $(seq 1 20); do
  sleep 3
  N=$(aws --profile localstack dynamodb scan --table-name gardien-tf-incidents --select COUNT --query Count --output text 2> /dev/null || echo 0)
  [ "${N:-0}" -gt 0 ] && break
done
if [ "${N:-0}" -gt 0 ]; then
  printf '\033[32m  OK  %s incident(s) dans gardien-tf-incidents\033[0m\n' "$N"
else
  printf '\033[31m  KO  pas d incident (docker compose logs localstack)\033[0m\n'
fi
aws --profile localstack s3 ls s3://gardien-tf-rapports-local --recursive

etape "Ressources créées par Terraform"
terraform -chdir="$DOSSIER" state list
printf '\n\033[32m%s\033[0m\n' "Pour tout supprimer : bash scripts/terraform-local.sh --detruire"

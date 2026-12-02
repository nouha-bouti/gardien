#!/bin/bash
# Supprime TOUT Gardien sur AWS, dans le bon ordre, pour ne plus rien payer.
#   À lancer depuis la racine du projet, avec les identifiants du Learner Lab
#   (Git Bash sur le PC, ou le terminal du Learner Lab) :
#
#     bash scripts/cleanup.sh            supprime l'application, le cluster, Jenkins, les services
#     bash scripts/cleanup.sh --tout     + le bucket d'état Terraform et la table de verrous (étape 0)
#
# Pourquoi un ordre ? Le Load Balancer et les disques EBS sont créés par KUBERNETES, pas par
# Terraform. S'ils restent, « terraform destroy » échoue (le VPC est encore utilisé) et ils
# continuent de coûter. On supprime donc d'abord ce que Kubernetes a créé.
set -uo pipefail

REGION=us-east-1
CLUSTER=gardien-eks
TOUT=${1:-}
cd "$(dirname "$0")/.."

etape() { echo; echo "==> $*"; }

etape "Identité AWS"
aws sts get-caller-identity --query Arn --output text || { echo "Pas d'identifiants AWS (Learner Lab démarré ? AWS Details > AWS CLI)"; exit 1; }

if aws eks describe-cluster --name "$CLUSTER" --region "$REGION" > /dev/null 2>&1; then
  etape "1. Ressources créées par Kubernetes (Load Balancer, disques EBS)"
  aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION" > /dev/null
  helm uninstall monitoring -n monitoring 2> /dev/null || true
  kubectl delete namespace monitoring --ignore-not-found --wait=true --timeout=180s || true
  kubectl delete namespace gardien --ignore-not-found --wait=true --timeout=300s || true

  VPC=$(aws eks describe-cluster --name "$CLUSTER" --region "$REGION" --query cluster.resourcesVpcConfig.vpcId --output text)
  echo "Attente de la suppression des Load Balancers du VPC $VPC..."
  for i in $(seq 1 30); do
    N=$(aws elb describe-load-balancers --region "$REGION" --query "length(LoadBalancerDescriptions[?VPCId=='$VPC'])" --output text)
    M=$(aws elbv2 describe-load-balancers --region "$REGION" --query "length(LoadBalancers[?VpcId=='$VPC'])" --output text 2> /dev/null || echo 0)
    [ "$N" = "0" ] && [ "$M" = "0" ] && { echo "Plus de Load Balancer."; break; }
    sleep 10
  done
else
  echo "Cluster $CLUSTER absent : étape Kubernetes ignorée."
fi

etape "2. terraform destroy (cluster EKS, nœuds, Jenkins, ECR, Lambda, SQS, DynamoDB, S3, SNS, alarmes, VPC)"
[ -d lambdas/build ] || python lambdas/build.py || python3 lambdas/build.py
(
  cd infra/terraform/aws
  terraform init -input=false -backend-config=backend.hcl > /dev/null
  terraform destroy -auto-approve -input=false -var interne_token=suppression
) || { echo "terraform destroy a échoué : relancez le script (certaines suppressions prennent du temps)"; exit 1; }

if [ "$TOUT" = "--tout" ]; then
  etape "3. État Terraform (bucket S3 + table de verrous)"
  (cd infra/terraform/etat && terraform destroy -auto-approve -input=false)
fi

etape "Vérification : ce qui pourrait encore coûter"
echo "- Clusters EKS       : $(aws eks list-clusters --region "$REGION" --query 'clusters' --output text)"
echo "- EC2 en marche      : $(aws ec2 describe-instances --region "$REGION" --filters Name=instance-state-name,Values=running,pending --query 'length(Reservations[].Instances[])' --output text)"
echo "- Disques EBS libres : $(aws ec2 describe-volumes --region "$REGION" --filters Name=status,Values=available --query 'length(Volumes)' --output text)"
echo "- Load Balancers     : $(aws elb describe-load-balancers --region "$REGION" --query 'length(LoadBalancerDescriptions)' --output text)"
echo "- Adresses IP fixes  : $(aws ec2 describe-addresses --region "$REGION" --query 'length(Addresses)' --output text)"
echo
echo "Si tout est à 0 (ou vide) : plus rien ne coûte. Sinon, supprimez le reste dans la console AWS."

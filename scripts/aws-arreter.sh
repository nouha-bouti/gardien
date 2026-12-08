#!/bin/bash
# Arrête la partie qui COÛTE (couche SESSION) à la fin de chaque essai. Mac (Terminal) ou Windows (Git Bash).
#
#   bash scripts/aws-arreter.sh
#
# Supprime : l'application dans EKS (et donc son Load Balancer et son disque EBS), Prometheus/Grafana,
#            le cluster EKS, les nœuds EC2, l'EC2 Jenkins.
# Garde    : la couche SOCLE (VPC, images ECR, SQS, DynamoDB, S3, Lambda, alertes budget) : quelques
#            centimes par mois. Prochain essai : bash scripts/aws-demarrer.sh (images déjà dans ECR).
# Fin du projet (tout supprimer) : bash scripts/cleanup.sh
set -uo pipefail
source "$(dirname "$0")/aws-commun.sh"
cd "$RACINE"

titre "ARRÊT DE LA SESSION AWS (le socle est gardé)"
verifier_outils aws terraform kubectl
verifier_identite

# --- 1. Ce que Kubernetes a créé lui-même (Terraform ne le connaît pas) --------------------------
if cluster_existe; then
  etape "1/3  Application et monitoring dans EKS (Load Balancer + disque EBS créés par Kubernetes)"
  aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION" --kubeconfig "$KUBECONFIG" > /dev/null
  command -v helm > /dev/null && helm uninstall monitoring -n monitoring > /dev/null 2>&1
  kubectl delete namespace monitoring --ignore-not-found --wait=true --timeout=180s > /dev/null 2>&1
  kubectl delete namespace "$NAMESPACE" --ignore-not-found --wait=true --timeout=300s > /dev/null 2>&1
  ok "namespaces supprimés"

  VPC=$(aws eks describe-cluster --name "$CLUSTER" --query cluster.resourcesVpcConfig.vpcId --output text)
  echo "Attente de la suppression du Load Balancer (VPC $VPC)..."
  for i in $(seq 1 36); do
    N=$(aws elb describe-load-balancers --query "length(LoadBalancerDescriptions[?VPCId=='$VPC'])" --output text)
    M=$(aws elbv2 describe-load-balancers --query "length(LoadBalancers[?VpcId=='$VPC'])" --output text 2> /dev/null || echo 0)
    [ "$N" = "0" ] && [ "${M:-0}" = "0" ] && break
    sleep 10
  done
  [ "$N" = "0" ] && ok "plus de Load Balancer" || avert "Load Balancer encore présent : terraform destroy risque d'échouer (relancer ce script)"
else
  etape "1/3  Pas de cluster $CLUSTER : rien à vider dans Kubernetes"
fi

# --- 2. Disques EBS orphelins (laissés par PostgreSQL si le namespace n'a pas pu être vidé) ------
etape "2/3  Disques EBS orphelins"
VOLS=$(aws ec2 describe-volumes --filters Name=status,Values=available Name=tag-key,Values=ebs.csi.aws.com/cluster \
       --query 'Volumes[].VolumeId' --output text)
for v in $VOLS; do aws ec2 delete-volume --volume-id "$v" && ok "disque $v supprimé"; done
[ -z "$VOLS" ] && ok "aucun"

# --- 3. terraform destroy de la couche SESSION -----------------------------------------------------
etape "3/3  terraform destroy : cluster EKS, nœuds, Jenkins (≈ 10 minutes)"
if aws s3api head-bucket --bucket "$ETAT_BUCKET" > /dev/null 2>&1; then
  tf_init session
  essayer tf session destroy -auto-approve -input=false -var "etat_bucket=$ETAT_BUCKET" > "$RENDU/session-destroy.log" 2>&1 \
    || { tail -30 "$RENDU/session-destroy.log"; echec "terraform destroy (session) : relance ce script dans 2 minutes"; }
  grep -E "^Destroy complete" "$RENDU/session-destroy.log" | tail -1
else
  avert "pas de bucket d'état $ETAT_BUCKET : rien à détruire avec Terraform"
fi
rm -f "$KUBECONFIG"

titre "SESSION ARRÊTÉE"
echo "Ce qui pourrait encore coûter (tout doit être à 0, sauf les adresses IP du socle : aucune) :"
ce_qui_coute
echo
echo "Budget :"
estimation_budget
echo
echo "Le socle reste (images ECR, Lambda, alertes budget). Prochain essai : bash scripts/aws-demarrer.sh"

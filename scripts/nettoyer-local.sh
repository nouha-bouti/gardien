#!/bin/bash
# Arrête et nettoie TOUT ce qui tourne en local — version macOS / Linux de nettoyer-local.ps1.
#
#   bash scripts/nettoyer-local.sh          arrête compose, Jenkins, supprime le namespace gardien de Minikube
#   bash scripts/nettoyer-local.sh --tout   + supprime les volumes (base, Jenkins), Terraform LocalStack et le cluster Minikube
set -uo pipefail
cd "$(dirname "$0")/.."
TOUT=0
[ "${1:-}" = "--tout" ] && TOUT=1
etape() { printf '\n\033[36m==> %s\033[0m\n' "$*"; }

if [ "$TOUT" -eq 1 ] && [ -f infra/terraform/local/terraform.tfstate ]; then
  etape "Terraform LocalStack : destroy"
  terraform -chdir=infra/terraform/local destroy -auto-approve
fi

etape "docker compose (application + LocalStack)"
if [ "$TOUT" -eq 1 ]; then docker compose down -v; else docker compose down; fi

etape "Jenkins local"
if [ "$TOUT" -eq 1 ]; then docker compose -f ci/jenkins/docker-compose.yml down -v; else docker compose -f ci/jenkins/docker-compose.yml down; fi

if minikube status > /dev/null 2>&1; then
  etape "Minikube"
  kubectl delete namespace gardien --ignore-not-found
  helm uninstall monitoring -n monitoring 2> /dev/null || true
  kubectl delete namespace monitoring --ignore-not-found
  if [ "$TOUT" -eq 1 ]; then minikube delete; else minikube stop; fi
fi

etape "Images et conteneurs inutiles"
docker image prune -f > /dev/null
docker ps -a --format "table {{.Names}}\t{{.Status}}"
printf '\n\033[32m%s\033[0m\n' "Nettoyage terminé."

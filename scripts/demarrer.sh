#!/bin/bash
# Rallume TOUT ce qu'il faut pour montrer Gardien, en une commande — version macOS de demarrer.ps1.
#
#   bash scripts/demarrer.sh              Minikube + LocalStack + Gardien dans Kubernetes + Prometheus + Grafana
#                                         + tableau de bord Kubernetes, et ouvre les pages dans le navigateur
#   bash scripts/demarrer.sh --jenkins    + Jenkins (http://localhost:8090)
#   bash scripts/demarrer.sh --arreter    ferme les accès (port-forwards, tableau de bord) ouverts par ce script
#
# Avant : Docker Desktop allumé, Gardien déjà déployé une fois (bash scripts/deployer-local.sh --sans-build --monitoring).
set -uo pipefail
cd "$(dirname "$0")/.."

JENKINS=0
ARRETER=0
for arg in "$@"; do
  case "$arg" in
    --jenkins) JENKINS=1 ;;
    --arreter) ARRETER=1 ;;
    *) echo "Option inconnue : $arg (options : --jenkins --arreter)"; exit 2 ;;
  esac
done

FICHIER_PID="${TMPDIR:-/tmp}/gardien-acces.pid"
JOURNAUX="${TMPDIR:-/tmp}/gardien-acces"
etape() { printf '\n\033[36m==> %s\033[0m\n' "$*"; }
echec() { printf '\033[31mÉCHEC : %s\033[0m\n' "$*"; exit 1; }

fermer_acces() {
  if [ -f "$FICHIER_PID" ]; then
    while read -r p; do kill "$p" 2> /dev/null; done < "$FICHIER_PID"
    rm -f "$FICHIER_PID"
  fi
}

if [ "$ARRETER" -eq 1 ]; then
  etape "Fermeture des accès"
  fermer_acces
  printf '\033[32m%s\033[0m\n' "Accès fermés. Minikube tourne encore : « minikube stop » pour l'arrêter."
  exit 0
fi

# --- 1. Docker et Minikube -------------------------------------------------------------------
etape "Docker Desktop"
docker version > /dev/null 2>&1 || echec "Docker Desktop n'est pas lancé (open -a Docker, puis attendre « Engine running »)"
echo "Docker répond"

etape "Minikube (Kubernetes v1.35.0)"
if ! minikube status > /dev/null 2>&1; then
  minikube start --driver=docker --cpus=2 --memory=4096 --kubernetes-version=v1.35.0 \
    || echec "minikube start (cluster d'une autre version ? minikube delete, puis bash scripts/tout-tester-mac.sh --depuis 4)"
fi
kubectl config use-context minikube > /dev/null
echo "Minikube tourne"

etape "LocalStack (AWS local)"
docker compose up -d localstack > /dev/null
echo "LocalStack : http://localhost:4566 (voir aussi https://app.localstack.cloud → Resource Browser)"

if [ "$JENKINS" -eq 1 ]; then
  etape "Jenkins"
  docker compose -f ci/jenkins/docker-compose.yml up -d > /dev/null
  echo "Jenkins : http://localhost:8090"
fi

# --- 2. Attendre que les pods soient prêts ---------------------------------------------------
etape "Attente des pods Gardien et du monitoring (jusqu'à 5 minutes)"
kubectl get namespace gardien > /dev/null 2>&1 || echec "Gardien n'est pas déployé : bash scripts/deployer-local.sh --sans-build --monitoring"
kubectl wait --for=condition=Available deployment --all -n gardien --timeout=300s
MONITORING=0
if kubectl get namespace monitoring > /dev/null 2>&1; then
  MONITORING=1
  kubectl wait --for=condition=Ready pod -l app.kubernetes.io/name=grafana -n monitoring --timeout=300s > /dev/null
  kubectl wait --for=condition=Ready pod -l app.kubernetes.io/name=prometheus -n monitoring --timeout=300s > /dev/null
fi

# --- 3. Ouvrir les accès (en arrière-plan, fermés par --arreter) -----------------------------
etape "Ouverture des accès"
fermer_acces
mkdir -p "$JOURNAUX"
lancer() {  # $1 = nom du journal, la suite = la commande
  local nom=$1; shift
  nohup "$@" > "$JOURNAUX/$nom.log" 2>&1 &
  echo $! >> "$FICHIER_PID"
}
lancer site kubectl port-forward -n gardien svc/web 8080:80
URLS=("http://localhost:8080")
if [ "$MONITORING" -eq 1 ]; then
  lancer prometheus kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-prometheus 9090:9090
  lancer grafana kubectl port-forward -n monitoring svc/monitoring-grafana 3000:80
  URLS+=("http://localhost:9090/targets" "http://localhost:3000")
fi
lancer tableau-de-bord minikube dashboard   # ouvre lui-même le navigateur
[ "$JENKINS" -eq 1 ] && URLS+=("http://localhost:8090")

sleep 5
for u in "${URLS[@]}"; do open "$u"; done

# --- 4. Résumé -------------------------------------------------------------------------------
etape "Tout est prêt"
printf '  %-22s %s\n' "Gardien (Kubernetes)" "http://localhost:8080"
if [ "$MONITORING" -eq 1 ]; then
  printf '  %-22s %s\n' "Prometheus" "http://localhost:9090"
  printf '  %-22s %s\n' "Grafana" "http://localhost:3000"
  MDP=$(kubectl get secret grafana-admin -n monitoring -o jsonpath='{.data.admin-password}' 2> /dev/null | base64 --decode)
  [ -n "$MDP" ] && printf '  %-22s admin / %s\n' "Grafana (compte)" "$MDP"
fi
printf '  %-22s %s\n' "Kubernetes" "s'ouvre tout seul (namespace « gardien » en haut)"
[ "$JENKINS" -eq 1 ] && printf '  %-22s %s\n' "Jenkins" "http://localhost:8090"
printf '  %-22s %s\n' "AWS local" "https://app.localstack.cloud → LocalStack Instances → Resource Browser"
printf '\n\033[32m%s\033[0m\n' "Les accès tournent en arrière-plan. Pour les fermer : bash scripts/demarrer.sh --arreter"
printf '\033[32m%s\033[0m\n' "Si une page ne répond plus (pod redémarré, Mac en veille) : relance bash scripts/demarrer.sh"

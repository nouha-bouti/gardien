#!/bin/bash
# Déploie Gardien sur MINIKUBE (overlay k8s/overlays/local) — version macOS / Linux de deployer-local.ps1.
#
#   bash scripts/deployer-local.sh                  construit les images, les charge dans Minikube, déploie
#   bash scripts/deployer-local.sh --sans-build     reprend les images déjà construites (ex. par Jenkins local)
#   bash scripts/deployer-local.sh --monitoring     installe aussi Prometheus + Grafana
#
# Prérequis : Docker Desktop allumé, minikube démarré
#   (minikube start --driver=docker --cpus=2 --memory=4096 --kubernetes-version=v1.35.0), fichier .env à la racine.
set -uo pipefail

SANS_BUILD=0
MONITORING=0
for arg in "$@"; do
  case "$arg" in
    --sans-build) SANS_BUILD=1 ;;
    --monitoring) MONITORING=1 ;;
    *) echo "Option inconnue : $arg (options : --sans-build --monitoring)"; exit 2 ;;
  esac
done

cd "$(dirname "$0")/.."

etape()    { printf '\n\033[36m==> %s\033[0m\n' "$*"; }
echec()    { printf '\033[31mÉCHEC : %s\033[0m\n' "$*"; exit 1; }
verifier() { [ "$1" -eq 0 ] || echec "$2"; }

# --- 1. Vérifications ---------------------------------------------------------------------
etape "Vérifications"
[ -f .env ] || echec "fichier .env introuvable dans $(pwd)"
minikube status > /dev/null 2>&1 || echec "Minikube n'est pas démarré : minikube start --driver=docker --cpus=2 --memory=4096 --kubernetes-version=v1.35.0"
kubectl config use-context minikube > /dev/null
verifier $? "impossible de sélectionner le contexte kubectl « minikube »"
minikube addons enable metrics-server > /dev/null   # nécessaire au HPA
echo "Minikube prêt, metrics-server activé"

# LocalStack (DynamoDB pour l'audit) tourne dans Docker, en dehors de Minikube
docker compose up -d localstack > /dev/null
echo "LocalStack démarré (docker compose) : audit DynamoDB disponible sur le port 4566"

# --- 2. Images ----------------------------------------------------------------------------
if [ "$SANS_BUILD" -eq 0 ]; then
  etape "Construction des images"
  docker build -t gardien-backend:local backend
  verifier $? "construction de l'image gardien-backend"
  docker build -t gardien-web:local frontend
  verifier $? "construction de l'image gardien-web"
else
  docker image inspect gardien-backend:local gardien-web:local > /dev/null 2>&1
  verifier $? "images gardien-backend:local / gardien-web:local absentes : lancez le job Jenkins (CIBLE=local) ou retirez --sans-build"
fi

# Minikube a son propre Docker : on y copie les images (même si elles viennent de Jenkins)
etape "Chargement des images dans Minikube (1 à 2 minutes)"
minikube image load gardien-backend:local
verifier $? "chargement de gardien-backend dans Minikube"
minikube image load gardien-web:local
verifier $? "chargement de gardien-web dans Minikube"

# --- 3. Namespace et secrets (jamais dans Git) ---------------------------------------------
etape "Namespace et secrets"
kubectl apply -f k8s/base/namespace.yaml > /dev/null
verifier $? "création du namespace gardien"

# Le .env devient le Secret « gardien-secrets » (mis à jour à chaque lancement)
kubectl create secret generic gardien-secrets -n gardien --from-env-file=.env --dry-run=client -o yaml | kubectl apply -f - > /dev/null
verifier $? "création du Secret gardien-secrets à partir de .env"

# Mot de passe de PostgreSQL : tiré au hasard une seule fois, puis gardé
if ! kubectl get secret gardien-db -n gardien > /dev/null 2>&1; then
  MDP=$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)
  kubectl create secret generic gardien-db -n gardien --from-literal=POSTGRES_PASSWORD="$MDP" > /dev/null
  verifier $? "création du Secret gardien-db"
  echo "Secret gardien-db créé (mot de passe PostgreSQL au hasard)"
fi

# --- 4. Déploiement ------------------------------------------------------------------------
etape "Déploiement : kubectl apply -k k8s/overlays/local"
kubectl apply -k k8s/overlays/local
verifier $? "kubectl apply -k k8s/overlays/local"

# Même tag « local » : on force les pods à repartir avec les nouvelles images
kubectl rollout restart deployment/api deployment/worker deployment/web -n gardien > /dev/null

etape "Attente des pods (jusqu'à 4 minutes par composant)"
kubectl rollout status statefulset/postgres -n gardien --timeout=240s
verifier $? "statefulset/postgres n'est pas prêt. Diagnostic : kubectl describe pod postgres-0 -n gardien"

# PostgreSQL ne lit POSTGRES_PASSWORD qu'à la création de ses fichiers : si le disque vient
# d'un ancien cluster, on lui redonne le mot de passe du Secret (sinon : password authentication failed)
MDP=$(kubectl get secret gardien-db -n gardien -o jsonpath='{.data.POSTGRES_PASSWORD}' | base64 --decode)
kubectl exec -n gardien postgres-0 -- psql -q -U gardien -d gardien -c "ALTER USER gardien WITH PASSWORD '$MDP';" > /dev/null
verifier $? "mise à jour du mot de passe PostgreSQL"

for objet in deployment/elasticmq deployment/api deployment/worker deployment/web; do
  kubectl rollout status "$objet" -n gardien --timeout=240s
  verifier $? "$objet n'est pas prêt. Diagnostic : kubectl get pods -n gardien ; kubectl describe pod -n gardien <nom> ; kubectl logs -n gardien <nom>"
done

# --- 5. Monitoring (facultatif) ------------------------------------------------------------
if [ "$MONITORING" -eq 1 ]; then
  etape "Prometheus et Grafana (Helm, 5 à 20 minutes selon la connexion)"
  CHART=oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack   # registre OCI : pas d'index à télécharger

  kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f - > /dev/null
  if ! kubectl get secret grafana-admin -n monitoring > /dev/null 2>&1; then
    MDP_GRAFANA=$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 16)
    kubectl create secret generic grafana-admin -n monitoring \
      --from-literal=admin-user=admin --from-literal=admin-password="$MDP_GRAFANA" > /dev/null
    verifier $? "création du Secret grafana-admin"
  fi

  if command -v helm > /dev/null 2>&1; then
    helm upgrade --install monitoring "$CHART" -n monitoring -f k8s/monitoring/values.yaml --wait --timeout 20m
  else
    # Pas de Helm sur le Mac (brew install helm) : on le lance DANS le nœud Minikube
    echo "helm absent : Helm sera lancé dans le nœud Minikube (ou : brew install helm)"
    minikube ssh 'command -v helm >/dev/null || (A=$(uname -m | sed "s/x86_64/amd64/;s/aarch64/arm64/"); curl -fsSL https://get.helm.sh/helm-v3.16.2-linux-$A.tar.gz | tar xz -C /tmp && sudo mv /tmp/linux-$A/helm /usr/local/bin/helm)'
    verifier $? "installation de Helm dans Minikube"
    minikube cp k8s/monitoring/values.yaml /home/docker/values-monitoring.yaml > /dev/null
    minikube ssh "sudo helm --kubeconfig /var/lib/minikube/kubeconfig upgrade --install monitoring $CHART -n monitoring -f /home/docker/values-monitoring.yaml --wait --timeout 20m"
  fi
  verifier $? "installation de kube-prometheus-stack (kubectl get pods -n monitoring : ImagePullBackOff ? voir le guide)"

  kubectl apply -f k8s/monitoring/servicemonitor.yaml -f k8s/monitoring/prometheusrule.yaml
  verifier $? "ServiceMonitor et PrometheusRule"
fi

# --- 6. Résumé -----------------------------------------------------------------------------
etape "Gardien tourne dans Minikube"
kubectl get pods -n gardien -o wide
echo
printf '\033[32m%s\033[0m\n' "Ouvrir le site (laisser cette commande tourner dans un 2e terminal) :"
echo "  kubectl port-forward -n gardien svc/web 8080:80      puis http://localhost:8080"
if [ "$MONITORING" -eq 1 ]; then
  MDP_GRAFANA=$(kubectl get secret grafana-admin -n monitoring -o jsonpath='{.data.admin-password}' | base64 --decode)
  echo "Grafana    : kubectl port-forward -n monitoring svc/monitoring-grafana 3000:80   puis http://localhost:3000 (admin / $MDP_GRAFANA)"
  echo "Prometheus : kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-prometheus 9090:9090   puis http://localhost:9090"
fi

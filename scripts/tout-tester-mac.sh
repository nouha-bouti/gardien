#!/bin/bash
# Enchaîne TOUS les tests locaux de Gardien sur Mac, dans l'ordre suivi par Ines sur Windows.
#
#   bash scripts/tout-tester-mac.sh               étapes 1 à 5
#   bash scripts/tout-tester-mac.sh --depuis 4    reprend à l'étape 4 (après une erreur corrigée, par ex.)
#   bash scripts/tout-tester-mac.sh --seulement 2 une seule étape
#
#   1. docker compose : application + LocalStack, puis scripts/tester-local.sh
#   2. Terraform contre LocalStack (scripts/terraform-local.sh)
#   3. Jenkins local : démarre Jenkins, puis TU crées le job dans le navigateur (le script attend)
#   4. Minikube : Gardien dans Kubernetes, puis scripts/tester-local.sh à travers Kubernetes
#   5. Prometheus + Grafana, puis ouvre toutes les pages (scripts/demarrer.sh)
#
# La première fois, il lance tout seul scripts/preparer-mac.sh (outils, Docker, .venv, profil localstack, .env).
# Ne modifie aucun fichier suivi par Git : rien à commiter ni à pousser.
set -uo pipefail
cd "$(dirname "$0")/.."

DEPUIS=1
JUSQUA=5
while [ $# -gt 0 ]; do
  case "$1" in
    --depuis) DEPUIS=$2; shift 2 ;;
    --seulement) DEPUIS=$2; JUSQUA=$2; shift 2 ;;
    *) echo "Option inconnue : $1 (options : --depuis N, --seulement N)"; exit 2 ;;
  esac
done

titre() { printf '\n\033[1;35m################  ÉTAPE %s : %s  ################\033[0m\n' "$1" "$2"; }
etape() { printf '\n\033[36m==> %s\033[0m\n' "$*"; }
ok()    { printf '\033[32m  OK  %s\033[0m\n' "$*"; }
avert() { printf '\033[33m  !!  %s\033[0m\n' "$*"; }
echec() { printf '\033[31mÉCHEC (étape %s) : %s\033[0m\n' "$ETAPE" "$*"
          printf 'Corrige, puis reprends avec :  bash scripts/tout-tester-mac.sh --depuis %s\n' "$ETAPE"; exit 1; }
faire() { [ "$1" -ge "$DEPUIS" ] && [ "$1" -le "$JUSQUA" ]; }

# Réessaie une commande jusqu'à 3 fois (connexion lente)
essayer() {
  local n
  for n in 1 2 3; do
    "$@" && return 0
    avert "échec ($n/3) : $* — nouvel essai dans 10 s"
    sleep 10
  done
  return 1
}

ETAPE=0
# Préparation du Mac faite automatiquement la première fois (outils, Docker, .venv, profil localstack, .env)
BESOIN=0
for outil in minikube kubectl terraform aws helm; do command -v "$outil" > /dev/null || BESOIN=1; done
[ -d .venv ] && [ -f .env ] || BESOIN=1
aws configure get endpoint_url --profile localstack > /dev/null 2>&1 || BESOIN=1
docker version > /dev/null 2>&1 || BESOIN=1
if [ "$BESOIN" -eq 1 ]; then
  printf '\n\033[1;35m################  PRÉPARATION DU MAC (une seule fois)  ################\033[0m\n'
  bash scripts/preparer-mac.sh || echec "préparation du Mac (bash scripts/preparer-mac.sh)"
fi
[ -f .env ] || echec "pas de .env"
docker version > /dev/null 2>&1 || echec "Docker Desktop n'est pas lancé (open -a Docker)"
[ -d .venv ] && source .venv/bin/activate
export PIP_DEFAULT_TIMEOUT=120 PIP_RETRIES=10 PIP_RESUME_RETRIES=30

# LocalStack relance init.sh à chaque démarrage : on attend que le DERNIER bloc [init] soit « Prêt »
attendre_localstack() {
  etape "Attente de LocalStack : création de la Lambda incident (5 minutes max)"
  for i in $(seq 1 100); do
    docker compose logs localstack 2>&1 | grep '\[init\]' | tail -1 | grep -q '\[init\] Pr' && { ok "LocalStack prêt"; return 0; }
    sleep 3
  done
  echec "LocalStack n'a pas fini son initialisation : docker compose logs localstack --tail 30 (jeton LOCALSTACK_AUTH_TOKEN ?)"
}

lancer_test() {
  if [ -f scripts/tester-local.sh ]; then
    bash scripts/tester-local.sh "$@"
  else
    avert "scripts/tester-local.sh introuvable : test sauté (fais git pull)"
    return 0
  fi
}

# =============================================================================================
ETAPE=1
if faire 1; then
  titre 1 "application avec docker compose"
  docker rm -f localstack my-jenkins jenkins-docker > /dev/null 2>&1
  for service in api worker lambdas web; do
    etape "Construction de l'image $service"
    essayer docker compose build "$service" || echec "docker compose build $service"
  done
  etape "Démarrage (7 conteneurs)"
  docker compose up -d || echec "docker compose up"
  attendre_localstack
  docker compose ps
  etape "Test de bout en bout"
  sleep 10
  lancer_test || { sleep 20; lancer_test; } || echec "tester-local.sh (docker compose logs worker / lambdas)"
  ok "étape 1 réussie"
fi

# =============================================================================================
ETAPE=2
if faire 2; then
  titre 2 "Terraform contre LocalStack"
  docker compose up -d localstack > /dev/null
  attendre_localstack
  bash scripts/terraform-local.sh || echec "terraform-local.sh"
  git restore infra/terraform/local/.terraform.lock.hcl 2> /dev/null
  ok "étape 2 réussie"
fi

# =============================================================================================
ETAPE=3
if faire 3; then
  titre 3 "Jenkins local"
  docker compose stop api worker web lambdas sqs postgres > /dev/null 2>&1
  etape "Construction et démarrage de Jenkins (10 à 20 minutes la 1re fois)"
  essayer docker compose -f ci/jenkins/docker-compose.yml up -d --build || echec "démarrage de Jenkins"
  for i in $(seq 1 60); do
    docker exec gardien-jenkins test -f /var/jenkins_home/secrets/initialAdminPassword 2> /dev/null && break
    docker exec gardien-jenkins test -f /var/jenkins_home/config.xml 2> /dev/null && break
    sleep 5
  done
  MDP=$(docker exec gardien-jenkins cat /var/jenkins_home/secrets/initialAdminPassword 2> /dev/null)
  open http://localhost:8090
  cat << FIN

  Jenkins est ouvert dans le navigateur (http://localhost:8090). À faire à la main :
    1. Mot de passe initial : ${MDP:-(déjà configuré : connecte-toi avec ton compte)}
    2. « Select plugins to install » → None → Install   (PAS « Install suggested plugins »)
    3. Crée ton compte → Save and Finish
    4. New Item → gardien → Pipeline → OK
       Pipeline script from SCM → Git → file:///depot → Branch */main → Script Path Jenkinsfile → Save
    5. Build Now ; si #1 échoue avec « network is unreachable », relance Build Now
       Attendu : Code → Tests → Construction des images → Scan Trivy en vert

FIN
  read -r -p "Appuie sur Entrée quand le build est VERT (ou tape « passer » pour continuer sans) : " reponse
  docker compose -f ci/jenkins/docker-compose.yml stop > /dev/null
  ok "Jenkins arrêté pour libérer la mémoire"
fi

# =============================================================================================
ETAPE=4
if faire 4; then
  titre 4 "Gardien dans Minikube"
  docker compose stop api worker web lambdas sqs postgres > /dev/null 2>&1
  docker compose up -d localstack > /dev/null
  docker compose -f ci/jenkins/docker-compose.yml stop > /dev/null 2>&1

  etape "Minikube (Kubernetes v1.35.0, 2 CPU, 4 Go)"
  demarrer_minikube() {
    minikube start --driver=docker --cpus=2 --memory=4096 --kubernetes-version=v1.35.0 2>&1 | tee "${TMPDIR:-/tmp}/gardien-minikube.log"
    return "${PIPESTATUS[0]}"
  }
  if ! minikube status > /dev/null 2>&1; then
    if ! demarrer_minikube; then
      # Un ancien cluster dans une autre version (ex. v1.37.0) ne peut pas être rétrogradé : on le recrée
      if grep -q "K8S_DOWNGRADE_UNSUPPORTED" "${TMPDIR:-/tmp}/gardien-minikube.log"; then
        avert "ancien cluster Minikube dans une autre version de Kubernetes : suppression et recréation en v1.35.0"
        minikube delete
        demarrer_minikube || echec "minikube start"
      else
        echec "minikube start"
      fi
    fi
  fi
  kubectl config use-context minikube > /dev/null

  etape "Attente du nœud Ready"
  if ! kubectl wait --for=condition=Ready node/minikube --timeout=180s > /dev/null 2>&1; then
    avert "nœud NotReady : on donne l'image du réseau des pods (kindnet) depuis Docker Desktop"
    IMG=$(kubectl get pod -n kube-system -l app=kindnet -o jsonpath='{.items[0].spec.containers[0].image}')
    [ -n "$IMG" ] && essayer docker pull "$IMG" && minikube image load "$IMG"
    kubectl delete pod -n kube-system -l app=kindnet > /dev/null 2>&1
    kubectl wait --for=condition=Ready node/minikube --timeout=300s || echec "le nœud reste NotReady (kubectl describe node minikube)"
  fi
  ok "nœud Ready"

  etape "Images déjà sur le Mac → Minikube (évite des téléchargements)"
  for img in postgres:16-alpine softwaremill/elasticmq-native:1.6.16; do
    docker image inspect "$img" > /dev/null 2>&1 || essayer docker pull "$img"
    minikube image load "$img"
  done

  # Les images de Gardien : celles de Jenkins si elles existent, sinon le script les construit
  if docker image inspect gardien-backend:local gardien-web:local > /dev/null 2>&1; then
    bash scripts/deployer-local.sh --sans-build || echec "deployer-local.sh"
  else
    bash scripts/deployer-local.sh || echec "deployer-local.sh"
  fi
  kubectl create clusterrolebinding kube-apiserver-kubelet-client --clusterrole=system:kubelet-api-admin \
    --user=kube-apiserver-kubelet-client > /dev/null 2>&1   # pour kubectl logs (sans effet s'il existe)

  etape "Test à travers Kubernetes"
  kubectl port-forward -n gardien svc/web 8080:80 > /dev/null 2>&1 &
  PF=$!
  sleep 5
  lancer_test; RESULTAT=$?
  kill $PF 2> /dev/null
  [ "$RESULTAT" -eq 0 ] || echec "tester-local.sh à travers Kubernetes (kubectl get pods -n gardien)"
  ok "étape 4 réussie"
fi

# =============================================================================================
ETAPE=5
if faire 5; then
  titre 5 "Prometheus et Grafana"
  if ! bash scripts/deployer-local.sh --sans-build --monitoring; then
    avert "installation incomplète : on télécharge les images du monitoring avec Docker Desktop"
    for i in $(kubectl get pods -n monitoring -o jsonpath='{range .items[*]}{range .spec.initContainers[*]}{.image}{"\n"}{end}{range .spec.containers[*]}{.image}{"\n"}{end}{end}' | sort -u); do
      echo "==> $i"; essayer docker pull "$i" && minikube image load "$i"
    done
    kubectl delete pod -n monitoring --all > /dev/null
    bash scripts/deployer-local.sh --sans-build --monitoring || echec "monitoring (kubectl get pods -n monitoring)"
  fi
  ok "étape 5 réussie"
  bash scripts/demarrer.sh
fi

printf '\n\033[1;32m%s\033[0m\n' "Étapes $DEPUIS à $JUSQUA terminées."
echo "Pour tout arrêter : bash scripts/demarrer.sh --arreter ; bash scripts/nettoyer-local.sh"
git status --short | grep -q . && avert "des fichiers suivis ont changé (git status) : annule-les avec  git restore .  — ne pousse rien"

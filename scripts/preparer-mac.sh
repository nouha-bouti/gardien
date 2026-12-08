#!/bin/bash
# Prépare un Mac pour tester Gardien en local (une seule fois).
#
#   bash scripts/preparer-mac.sh
#
# Installe les outils avec Homebrew, crée l'environnement Python (.venv), configure le profil
# AWS CLI « localstack », vérifie Docker Desktop et le fichier .env.
# Ne modifie aucun fichier suivi par Git : rien à pousser après.
set -uo pipefail
cd "$(dirname "$0")/.."

etape() { printf '\n\033[36m==> %s\033[0m\n' "$*"; }
ok()    { printf '\033[32m  OK  %s\033[0m\n' "$*"; }
avert() { printf '\033[33m  !!  %s\033[0m\n' "$*"; }
echec() { printf '\033[31mÉCHEC : %s\033[0m\n' "$*"; exit 1; }

[ "$(uname -s)" = "Darwin" ] || echec "ce script est pour macOS"

# --- 1. Outils -------------------------------------------------------------------------------
etape "Outils (Homebrew)"
command -v brew > /dev/null || echec "Homebrew manque. Installe-le depuis https://brew.sh puis relance ce script."
brew install minikube kubectl terraform awscli helm python@3.12
for outil in minikube kubectl terraform aws helm python3 git; do
  command -v "$outil" > /dev/null && ok "$outil" || echec "$outil introuvable après brew install"
done

# --- 2. Docker Desktop ---------------------------------------------------------------------
etape "Docker Desktop"
if ! docker version --format '{{.Server.Version}}' > /dev/null 2>&1; then
  echo "Démarrage de Docker Desktop..."
  open -a Docker 2> /dev/null || echec "Docker Desktop n'est pas installé : https://www.docker.com/products/docker-desktop/"
  for i in $(seq 1 60); do
    docker version > /dev/null 2>&1 && break
    sleep 3
  done
fi
docker version --format '{{.Server.Version}}' > /dev/null 2>&1 || echec "Docker ne répond pas : ouvre Docker Desktop et attends « Engine running »"
ok "Docker $(docker version --format '{{.Server.Version}}')"
MEM=$(docker info --format '{{.MemTotal}}' 2> /dev/null || echo 0)
MEM_GO=$((MEM / 1024 / 1024 / 1024))
if [ "$MEM_GO" -lt 7 ]; then
  avert "Docker Desktop n'a que ${MEM_GO} Go : Settings → Resources → Memory → 8 Go ou plus, puis Apply & restart"
else
  ok "mémoire Docker : ${MEM_GO} Go"
fi
if [ "$(uname -m)" = "arm64" ]; then
  avert "Mac Apple Silicon : vérifie Docker Desktop → Settings → General → « Use Rosetta for x86_64/amd64 emulation » (Lambda de LocalStack)"
fi

# --- 3. Python (.venv) ---------------------------------------------------------------------
etape "Environnement Python (.venv)"
[ -d .venv ] || python3 -m venv .venv
.venv/bin/python -m pip install --quiet --upgrade pip
ok ".venv prêt (dans chaque nouveau terminal : source .venv/bin/activate)"

# --- 4. Profil AWS CLI « localstack » -------------------------------------------------------
etape "Profil AWS CLI « localstack »"
aws configure set aws_access_key_id test --profile localstack
aws configure set aws_secret_access_key test --profile localstack
aws configure set region us-east-1 --profile localstack
aws configure set endpoint_url http://localhost:4566 --profile localstack
ok "profil localstack (endpoint http://localhost:4566, clés de test)"

# --- 5. Jeton LocalStack -------------------------------------------------------------------
etape "Jeton LocalStack"
if [ -n "${LOCALSTACK_AUTH_TOKEN:-}" ]; then
  ok "LOCALSTACK_AUTH_TOKEN est défini"
else
  avert "LOCALSTACK_AUTH_TOKEN n'est pas défini. Une fois :"
  echo "      echo 'export LOCALSTACK_AUTH_TOKEN=\"ton-jeton\"' >> ~/.zshrc && source ~/.zshrc"
  echo "      (jeton : https://app.localstack.cloud → Settings → Auth Tokens ; ne le mets jamais dans .env ni dans Git)"
fi

# --- 6. Fichier .env -----------------------------------------------------------------------
etape "Fichier .env"
if [ ! -f .env ]; then
  cp .env.exemple .env
  JETON=$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32)
  sed -i '' -e "s/^MOCK=.*/MOCK=1/" -e "s/^INTERNE_TOKEN=.*/INTERNE_TOKEN=$JETON/" .env
  avert ".env créé depuis .env.exemple (MOCK=1, INTERNE_TOKEN au hasard). Remplis EMAIL_MANAGER si tu veux."
else
  ok ".env existe"
fi
grep -qE '^API_KEY="' .env && avert "API_KEY a des guillemets dans .env : enlève-les (sinon la clé est fausse dans Kubernetes)"
grep -qE '^INTERNE_TOKEN=.+' .env || avert "INTERNE_TOKEN est vide dans .env"

chmod +x scripts/*.sh 2> /dev/null

etape "Mac prêt"
echo "Ensuite :  bash scripts/tout-tester-mac.sh     (toutes les étapes, une par une)"
echo "Ou étape par étape : voir GUIDE-MAC.md"

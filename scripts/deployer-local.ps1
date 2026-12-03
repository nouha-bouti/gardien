<#
  Déploie Gardien sur MINIKUBE (overlay k8s/overlays/local).
  À lancer depuis n'importe où dans le projet :

    .\scripts\deployer-local.ps1               construit les images, les charge dans Minikube, déploie
    .\scripts\deployer-local.ps1 -SansBuild    reprend les images déjà construites (ex. par Jenkins local)
    .\scripts\deployer-local.ps1 -Monitoring   installe aussi Prometheus + Grafana (Minikube à 6 Go)

  Prérequis : Docker Desktop allumé, « minikube start », fichier .env à la racine du projet.
  Avant : arrêter Gardien dans docker compose (docker compose down), sinon la RAM ne suffit pas.
#>
param([switch]$SansBuild, [switch]$Monitoring)

# « Continue » : avec « Stop », PowerShell 5.1 s'arrête dès qu'un outil écrit un simple message sur stderr.
# Chaque commande importante est vérifiée par Verifier.
$ErrorActionPreference = "Continue"
$racine = Split-Path -Parent $PSScriptRoot
Set-Location $racine

function Etape([string]$texte) { Write-Host "`n==> $texte" -ForegroundColor Cyan }
function Echec([string]$message) { Write-Host "ÉCHEC : $message" -ForegroundColor Red; exit 1 }
function Verifier([string]$message) { if ($LASTEXITCODE -ne 0) { Echec $message } }

# --- 1. Vérifications -----------------------------------------------------------------
Etape "Vérifications"
if (-not (Test-Path ".env")) { Echec "fichier .env introuvable dans $racine" }
minikube status *> $null
if ($LASTEXITCODE -ne 0) { Echec "Minikube n'est pas démarré : minikube start --driver=docker" }
kubectl config use-context minikube | Out-Null
Verifier "impossible de sélectionner le contexte kubectl « minikube »"
minikube addons enable metrics-server | Out-Null   # nécessaire au HPA
Write-Host "Minikube prêt, metrics-server activé"

# LocalStack (DynamoDB pour l'audit) tourne dans Docker sur le PC, en dehors de Minikube
docker compose up -d localstack | Out-Null
Write-Host "LocalStack démarré (docker compose) : audit DynamoDB disponible sur le port 4566"

# --- 2. Images --------------------------------------------------------------------------
if (-not $SansBuild) {
    Etape "Construction des images"
    docker build -t gardien-backend:local backend
    Verifier "construction de l'image gardien-backend"
    docker build -t gardien-web:local frontend
    Verifier "construction de l'image gardien-web"
} else {
    docker image inspect gardien-backend:local gardien-web:local *> $null
    Verifier "images gardien-backend:local / gardien-web:local absentes : lancez le job Jenkins (CIBLE=local) ou retirez -SansBuild"
}

# Minikube a son propre Docker : on y copie les images (même si elles viennent de Jenkins)
Etape "Chargement des images dans Minikube (1 à 2 minutes)"
minikube image load gardien-backend:local
Verifier "chargement de gardien-backend dans Minikube"
minikube image load gardien-web:local
Verifier "chargement de gardien-web dans Minikube"

# --- 3. Namespace et secrets (jamais dans Git) -------------------------------------------
Etape "Namespace et secrets"
kubectl apply -f k8s/base/namespace.yaml | Out-Null
Verifier "création du namespace gardien"

# Le .env devient le Secret « gardien-secrets » (mis à jour à chaque lancement)
kubectl create secret generic gardien-secrets -n gardien --from-env-file=.env --dry-run=client -o yaml | kubectl apply -f - | Out-Null
Verifier "création du Secret gardien-secrets à partir de .env"

# Mot de passe de PostgreSQL : tiré au hasard une seule fois, puis gardé
kubectl get secret gardien-db -n gardien *> $null
if ($LASTEXITCODE -ne 0) {
    $mdp = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 24 | ForEach-Object { [char]$_ })
    kubectl create secret generic gardien-db -n gardien --from-literal=POSTGRES_PASSWORD=$mdp | Out-Null
    Verifier "création du Secret gardien-db"
    Write-Host "Secret gardien-db créé (mot de passe PostgreSQL au hasard)"
}

# --- 4. Déploiement ------------------------------------------------------------------------
Etape "Déploiement : kubectl apply -k k8s/overlays/local"
kubectl apply -k k8s/overlays/local
Verifier "kubectl apply -k k8s/overlays/local"

# Même tag « local » : on force les pods à repartir avec les nouvelles images
kubectl rollout restart deployment/api deployment/worker deployment/web -n gardien | Out-Null

Etape "Attente des pods (jusqu'à 4 minutes par composant)"
kubectl rollout status statefulset/postgres -n gardien --timeout=240s
Verifier "statefulset/postgres n'est pas prêt. Diagnostic : kubectl describe pod postgres-0 -n gardien"

# PostgreSQL ne lit POSTGRES_PASSWORD qu'à la création de ses fichiers : si le disque vient
# d'un ancien cluster, on lui redonne le mot de passe du Secret (sinon : password authentication failed)
$b64 = kubectl get secret gardien-db -n gardien -o jsonpath="{.data.POSTGRES_PASSWORD}"
$mdp = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
kubectl exec -n gardien postgres-0 -- psql -q -U gardien -d gardien -c "ALTER USER gardien WITH PASSWORD '$mdp';" | Out-Null
Verifier "mise à jour du mot de passe PostgreSQL"

foreach ($objet in "deployment/elasticmq", "deployment/api", "deployment/worker", "deployment/web") {
    kubectl rollout status $objet -n gardien --timeout=240s
    Verifier "$objet n'est pas prêt. Diagnostic : kubectl get pods -n gardien ; kubectl describe pod -n gardien <nom> ; kubectl logs -n gardien <nom>"
}

# --- 5. Monitoring (facultatif) ------------------------------------------------------------
if ($Monitoring) {
    Etape "Prometheus et Grafana (Helm, 3 à 8 minutes)"
    # helm.exe peut être bloqué par Windows (Smart App Control / stratégie de l'entreprise) :
    # dans ce cas, on lance Helm DANS le nœud Minikube (Linux), qui a déjà accès au cluster.
    $helmWindows = $true
    try { helm version --short *> $null; if ($LASTEXITCODE -ne 0) { $helmWindows = $false } } catch { $helmWindows = $false }
    $kc = "--kubeconfig /var/lib/minikube/kubeconfig"
    if (-not $helmWindows) {
        Write-Host "helm.exe bloqué ou absent : Helm sera lancé dans le nœud Minikube" -ForegroundColor Yellow
        minikube ssh 'command -v helm >/dev/null || (curl -fsSL https://get.helm.sh/helm-v3.16.2-linux-amd64.tar.gz | tar xz -C /tmp && sudo mv /tmp/linux-amd64/helm /usr/local/bin/helm)'
        Verifier "installation de Helm dans Minikube"
        minikube cp k8s/monitoring/values.yaml /home/docker/values-monitoring.yaml | Out-Null
        Verifier "copie de values.yaml dans Minikube"
    }
    # Chart pris dans le registre OCI (ghcr.io) : pas besoin de télécharger l'index complet du dépôt

    kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f - | Out-Null
    kubectl get secret grafana-admin -n monitoring *> $null
    if ($LASTEXITCODE -ne 0) {
        $mdpGrafana = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 16 | ForEach-Object { [char]$_ })
        kubectl create secret generic grafana-admin -n monitoring --from-literal=admin-user=admin --from-literal=admin-password=$mdpGrafana | Out-Null
        Verifier "création du Secret grafana-admin"
    }

    if ($helmWindows) {
        helm upgrade --install monitoring oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack -n monitoring -f k8s/monitoring/values.yaml --wait --timeout 20m
    } else {
        minikube ssh "sudo helm $kc upgrade --install monitoring oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack -n monitoring -f /home/docker/values-monitoring.yaml --wait --timeout 20m"
    }
    Verifier "installation de kube-prometheus-stack (kubectl get pods -n monitoring)"

    kubectl apply -f k8s/monitoring/servicemonitor.yaml -f k8s/monitoring/prometheusrule.yaml
    Verifier "ServiceMonitor et PrometheusRule"
}

# --- 6. Résumé -------------------------------------------------------------------------------
Etape "Gardien tourne dans Minikube"
kubectl get pods -n gardien -o wide
Write-Host ""
Write-Host "Ouvrir le site (laisser cette commande tourner dans un 2e terminal) :" -ForegroundColor Green
Write-Host "  kubectl port-forward -n gardien svc/web 8080:80      puis http://localhost:8080"
if ($Monitoring) {
    $b64 = kubectl get secret grafana-admin -n monitoring -o jsonpath="{.data.admin-password}"
    $mdpGrafana = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
    Write-Host "Grafana    : kubectl port-forward -n monitoring svc/monitoring-grafana 3000:80   puis http://localhost:3000 (admin / $mdpGrafana)"
    Write-Host "Prometheus : kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-prometheus 9090:9090   puis http://localhost:9090"
}

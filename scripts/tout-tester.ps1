<#
  UNE SEULE COMMANDE pour tout lancer et tout tester sur Windows (version Windows de tout-tester-mac.sh).

    .\scripts\tout-tester.ps1                 étapes 1 à 5, puis ouvre toutes les pages
    .\scripts\tout-tester.ps1 -SansJenkins    saute l'étape 3 (Jenkins, la seule qui demande des clics)
    .\scripts\tout-tester.ps1 -Depuis 4       reprend à l'étape 4 (après une erreur corrigée)
    .\scripts\tout-tester.ps1 -Seulement 2    une seule étape

    1. docker compose : application + LocalStack, puis tester-local.ps1 -AvecIncident
    2. Terraform contre LocalStack (terraform-local.ps1)
    3. Jenkins local : un build CIBLE=local (le script attend que tu cliques « Build »)
    4. Minikube : Gardien dans Kubernetes, puis tester-local.ps1 à travers Kubernetes
    5. Prometheus + Grafana, puis demarrer.ps1 ouvre toutes les pages

  Avant : Docker Desktop allumé, fichier .env à la racine. Rien n'est commité ni poussé.
#>
param([int]$Depuis = 1, [int]$Seulement = 0, [switch]$SansJenkins)

$ErrorActionPreference = "Continue"
$racine = Split-Path -Parent $PSScriptRoot
Set-Location $racine
$jusqua = 5
if ($Seulement -gt 0) { $Depuis = $Seulement; $jusqua = $Seulement }
$script:etape = 0

function Titre([int]$n, [string]$texte) { Write-Host "`n################  ÉTAPE $n : $texte  ################" -ForegroundColor Magenta }
function Etape([string]$texte) { Write-Host "`n==> $texte" -ForegroundColor Cyan }
function Ok([string]$texte) { Write-Host "  OK  $texte" -ForegroundColor Green }
function Avert([string]$texte) { Write-Host "  !!  $texte" -ForegroundColor Yellow }
function Echec([string]$message) {
    Write-Host "ÉCHEC (étape $script:etape) : $message" -ForegroundColor Red
    Write-Host "Corrige, puis reprends avec :  .\scripts\tout-tester.ps1 -Depuis $script:etape"
    exit 1
}
function Faire([int]$n) { return ($n -ge $Depuis -and $n -le $jusqua) }

# Réessaie une commande jusqu'à 3 fois (connexion lente)
function Essayer([scriptblock]$commande, [string]$nom) {
    for ($n = 1; $n -le 3; $n++) {
        & $commande
        if ($LASTEXITCODE -eq 0) { return $true }
        Avert "échec ($n/3) : $nom - nouvel essai dans 10 s"
        Start-Sleep -Seconds 10
    }
    return $false
}

# LocalStack relance init.sh à chaque démarrage : on attend que le DERNIER bloc [init] soit « Prêt »
function Attendre-LocalStack {
    Etape "Attente de LocalStack : création de la Lambda incident (5 minutes max)"
    for ($i = 0; $i -lt 100; $i++) {
        $derniere = docker compose logs localstack 2>$null | Select-String "\[init\]" | Select-Object -Last 1
        if ($derniere -and $derniere.Line -match "\[init\] Pr") { Ok "LocalStack prêt"; return }
        Start-Sleep -Seconds 3
    }
    Echec "LocalStack n'a pas fini son initialisation : docker compose logs localstack --tail 30 (jeton LOCALSTACK_AUTH_TOKEN ?)"
}

if (-not (Test-Path ".env")) { Echec "fichier .env introuvable" }
docker version --format "{{.Server.Version}}" *> $null
if ($LASTEXITCODE -ne 0) { Echec "Docker Desktop n'est pas lancé (attendre « Engine running »)" }
$env:PIP_DEFAULT_TIMEOUT = "120"; $env:PIP_RETRIES = "10"; $env:PIP_RESUME_RETRIES = "30"

# =============================================================================================
$script:etape = 1
if (Faire 1) {
    Titre 1 "application avec docker compose"
    docker rm -f localstack my-jenkins jenkins-docker 2>$null | Out-Null
    minikube stop 2>$null | Out-Null                       # libère la mémoire pour docker compose
    foreach ($s in "api", "worker", "lambdas", "web") {
        Etape "Image $s"
        if (-not (Essayer { docker compose build $s } "docker compose build $s")) { Echec "docker compose build $s" }
    }
    Etape "Démarrage (7 conteneurs)"
    docker compose up -d
    if ($LASTEXITCODE -ne 0) { Echec "docker compose up" }
    Attendre-LocalStack
    docker compose ps
    Etape "Test de bout en bout"
    Start-Sleep -Seconds 10
    .\scripts\tester-local.ps1 -AvecIncident
    if ($LASTEXITCODE -ne 0) {
        Avert "premier appel de la Lambda souvent lent : 2e essai dans 20 s"
        Start-Sleep -Seconds 20
        .\scripts\tester-local.ps1 -AvecIncident
        if ($LASTEXITCODE -ne 0) { Echec "tester-local.ps1 (docker compose logs worker / localstack)" }
    }
    Ok "étape 1 réussie"
}

# =============================================================================================
$script:etape = 2
if (Faire 2) {
    Titre 2 "Terraform contre LocalStack"
    docker compose up -d localstack | Out-Null
    Attendre-LocalStack
    .\scripts\terraform-local.ps1
    if ($LASTEXITCODE -ne 0) { Echec "terraform-local.ps1" }
    git restore infra/terraform 2>$null                    # terraform fmt / lock : rien à commiter
    Ok "étape 2 réussie"
}

# =============================================================================================
$script:etape = 3
if ((Faire 3) -and -not $SansJenkins) {
    Titre 3 "Jenkins local"
    docker compose stop api worker web lambdas sqs postgres 2>$null | Out-Null
    Etape "Jenkins (reconstruit si l'image a changé)"
    if (-not (Essayer { docker compose -f ci/jenkins/docker-compose.yml up -d --build } "démarrage de Jenkins")) { Echec "démarrage de Jenkins" }
    Start-Sleep -Seconds 20
    $mdp = docker exec gardien-jenkins cat /var/jenkins_home/secrets/initialAdminPassword 2>$null
    Start-Process "http://localhost:8090/job/gardien/"
    Write-Host ""
    Write-Host "  Jenkins est ouvert dans le navigateur. À faire :" -ForegroundColor Yellow
    if ($mdp) { Write-Host "   - 1re fois : mot de passe $mdp, « Select plugins to install » → None, crée le compte et le job (GUIDE-LOCAL.md, phase D)" }
    Write-Host "   - Build with Parameters → CIBLE = local → Build (ou Build Now)"
    Write-Host "   - Attendu : Tests → Construction des images → Scan Trivy en vert"
    Write-Host "   - Si le build échoue avec « network is unreachable » : relance-le"
    Write-Host ""
    $null = Read-Host "Appuie sur Entrée quand le build est VERT (ou Entrée pour continuer sans)"
    docker compose -f ci/jenkins/docker-compose.yml stop | Out-Null
    Ok "Jenkins arrêté pour libérer la mémoire"
}

# =============================================================================================
$script:etape = 4
if (Faire 4) {
    Titre 4 "Gardien dans Minikube"
    docker compose stop api worker web lambdas sqs postgres 2>$null | Out-Null
    docker compose -f ci/jenkins/docker-compose.yml stop 2>$null | Out-Null
    docker compose up -d localstack | Out-Null

    Etape "Minikube (Kubernetes v1.35.0, 2 CPU, 4 Go)"
    minikube status *> $null
    if ($LASTEXITCODE -ne 0) {
        minikube start --driver=docker --cpus=2 --memory=4096 --kubernetes-version=v1.35.0 2>&1 | Tee-Object -Variable sortieMinikube
        if ($LASTEXITCODE -ne 0) {
            # Un ancien cluster dans une autre version (ex. v1.37.0) ne peut pas être rétrogradé : on le recrée
            if (($sortieMinikube | Out-String) -match "K8S_DOWNGRADE_UNSUPPORTED") {
                Avert "ancien cluster Minikube dans une autre version de Kubernetes : suppression et recréation en v1.35.0"
                minikube delete
                minikube start --driver=docker --cpus=2 --memory=4096 --kubernetes-version=v1.35.0
            }
            if ($LASTEXITCODE -ne 0) { Echec "minikube start" }
        }
    }
    kubectl config use-context minikube | Out-Null

    Etape "Attente du nœud Ready"
    kubectl wait --for=condition=Ready node/minikube --timeout=180s *> $null
    if ($LASTEXITCODE -ne 0) {
        Avert "nœud NotReady : on donne l'image du réseau des pods (kindnet) depuis Docker Desktop"
        $img = kubectl get pod -n kube-system -l app=kindnet -o jsonpath="{.items[0].spec.containers[0].image}"
        if ($img) { if (Essayer { docker pull $img } "docker pull $img") { minikube image load $img } }
        kubectl delete pod -n kube-system -l app=kindnet | Out-Null
        kubectl wait --for=condition=Ready node/minikube --timeout=300s
        if ($LASTEXITCODE -ne 0) { Echec "le nœud reste NotReady (kubectl describe node minikube)" }
    }
    Ok "nœud Ready"
    kubectl create clusterrolebinding kube-apiserver-kubelet-client --clusterrole=system:kubelet-api-admin --user=kube-apiserver-kubelet-client 2>$null | Out-Null

    Etape "Images déjà sur le PC → Minikube (évite des téléchargements)"
    foreach ($img in "postgres:16-alpine", "softwaremill/elasticmq-native:1.6.16") {
        docker image inspect $img *> $null
        if ($LASTEXITCODE -ne 0) { $null = Essayer { docker pull $img } "docker pull $img" }
        minikube image load $img
    }

    docker image inspect gardien-backend:local gardien-web:local *> $null
    if ($LASTEXITCODE -eq 0) { .\scripts\deployer-local.ps1 -SansBuild } else { .\scripts\deployer-local.ps1 }
    if ($LASTEXITCODE -ne 0) { Echec "deployer-local.ps1" }

    Etape "Test à travers Kubernetes"
    $pf = Start-Process kubectl -ArgumentList "port-forward -n gardien svc/web 8080:80" -WindowStyle Hidden -PassThru
    Start-Sleep -Seconds 5
    .\scripts\tester-local.ps1
    $resultat = $LASTEXITCODE
    Stop-Process -Id $pf.Id -Force -ErrorAction SilentlyContinue
    if ($resultat -ne 0) { Echec "tester-local.ps1 à travers Kubernetes (kubectl get pods -n gardien)" }
    Ok "étape 4 réussie"
}

# =============================================================================================
$script:etape = 5
if (Faire 5) {
    Titre 5 "Prometheus et Grafana"
    .\scripts\deployer-local.ps1 -SansBuild -Monitoring
    if ($LASTEXITCODE -ne 0) {
        Avert "installation incomplète : on télécharge les images du monitoring avec Docker Desktop"
        $images = kubectl get pods -n monitoring -o jsonpath="{range .items[*]}{range .spec.initContainers[*]}{.image}{'\n'}{end}{range .spec.containers[*]}{.image}{'\n'}{end}{end}" | Where-Object { $_ } | Sort-Object -Unique
        foreach ($i in $images) {
            Write-Host "==> $i" -ForegroundColor Cyan
            if (Essayer { docker pull $i } "docker pull $i") { minikube image load $i }
        }
        kubectl delete pod -n monitoring --all | Out-Null
        .\scripts\deployer-local.ps1 -SansBuild -Monitoring
        if ($LASTEXITCODE -ne 0) { Echec "monitoring (kubectl get pods -n monitoring)" }
    }
    Ok "étape 5 réussie"
    .\scripts\demarrer.ps1
}

Write-Host "`nÉtapes $Depuis à $jusqua terminées." -ForegroundColor Green
Write-Host "Pour tout arrêter : .\scripts\demarrer.ps1 -Arreter ; .\scripts\nettoyer-local.ps1"
if (git status --porcelain) { Avert "des fichiers suivis ont changé (git status) : git restore . — ne pousse rien" }

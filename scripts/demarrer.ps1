<#
  Rallume TOUT ce qu'il faut pour montrer Gardien, en une commande (après un redémarrage du PC par exemple).

    .\scripts\demarrer.ps1              Minikube + LocalStack + Gardien dans Kubernetes + Prometheus + Grafana
                                        + tableau de bord Kubernetes, et ouvre les pages dans le navigateur
    .\scripts\demarrer.ps1 -Jenkins     + Jenkins (http://localhost:8090)
    .\scripts\demarrer.ps1 -Arreter     ferme les accès (port-forwards, tableau de bord) ouverts par ce script

  Avant : Docker Desktop allumé. Gardien doit déjà avoir été déployé une fois
  (.\scripts\deployer-local.ps1 -SansBuild -Monitoring).

  Pourquoi pas tout dans docker compose ? Prometheus et Grafana tournent DANS Kubernetes (Minikube) :
  ils redémarrent tout seuls avec Minikube ; seul l'accès depuis le navigateur (port-forward) est à rouvrir.
  Jenkins a son propre docker compose (ci/jenkins). Tout allumer en même temps demande beaucoup de mémoire :
  la version docker compose de l'application n'est donc pas lancée ici (elle utiliserait le même port 8080).
#>
param([switch]$Jenkins, [switch]$Arreter)

$ErrorActionPreference = "Continue"
$racine = Split-Path -Parent $PSScriptRoot
Set-Location $racine
$fichierPid = Join-Path $env:TEMP "gardien-acces.pid"

function Etape([string]$texte) { Write-Host "`n==> $texte" -ForegroundColor Cyan }
function Echec([string]$message) { Write-Host "ÉCHEC : $message" -ForegroundColor Red; exit 1 }

function Fermer-Acces {
    if (Test-Path $fichierPid) {
        Get-Content $fichierPid | ForEach-Object { Stop-Process -Id ([int]$_) -Force -ErrorAction SilentlyContinue }
        Remove-Item $fichierPid -Force
    }
}

if ($Arreter) {
    Etape "Fermeture des accès"
    Fermer-Acces
    Write-Host "Accès fermés. Minikube tourne encore : « minikube stop » pour l'arrêter." -ForegroundColor Green
    exit 0
}

# --- 1. Docker et Minikube ------------------------------------------------------------------
Etape "Docker Desktop"
docker version --format "{{.Server.Version}}" *> $null
if ($LASTEXITCODE -ne 0) { Echec "Docker Desktop n'est pas lancé (attendre « Engine running »)" }
Write-Host "Docker répond"

Etape "Minikube (Kubernetes v1.35.0)"
minikube status *> $null
if ($LASTEXITCODE -ne 0) {
    minikube start --driver=docker --cpus=2 --memory=4096 --kubernetes-version=v1.35.0
    if ($LASTEXITCODE -ne 0) { Echec "minikube start" }
}
kubectl config use-context minikube | Out-Null
Write-Host "Minikube tourne"

Etape "LocalStack (AWS local)"
docker compose up -d localstack | Out-Null
Write-Host "LocalStack : http://localhost:4566 (voir aussi https://app.localstack.cloud → Resource Browser)"

if ($Jenkins) {
    Etape "Jenkins"
    docker compose -f ci/jenkins/docker-compose.yml up -d | Out-Null
    Write-Host "Jenkins : http://localhost:8090"
}

# --- 2. Attendre que les pods soient prêts --------------------------------------------------
Etape "Attente des pods Gardien et du monitoring (jusqu'à 5 minutes)"
kubectl get namespace gardien *> $null
if ($LASTEXITCODE -ne 0) { Echec "Gardien n'est pas déployé : .\scripts\deployer-local.ps1 -SansBuild -Monitoring" }
kubectl wait --for=condition=Available deployment --all -n gardien --timeout=300s
kubectl get namespace monitoring *> $null
$monitoring = ($LASTEXITCODE -eq 0)
if ($monitoring) {
    kubectl wait --for=condition=Ready pod -l app.kubernetes.io/name=grafana -n monitoring --timeout=300s | Out-Null
    kubectl wait --for=condition=Ready pod -l app.kubernetes.io/name=prometheus -n monitoring --timeout=300s | Out-Null
}

# --- 3. Ouvrir les accès (fenêtres réduites, fermées par -Arreter) ---------------------------
Etape "Ouverture des accès"
Fermer-Acces
$pids = @()
$acces = @(
    @{ nom = "Gardien (Kubernetes)"; args = "port-forward -n gardien svc/web 8080:80"; url = "http://localhost:8080" }
)
if ($monitoring) {
    $acces += @{ nom = "Prometheus"; args = "port-forward -n monitoring svc/monitoring-kube-prometheus-prometheus 9090:9090"; url = "http://localhost:9090/targets" }
    $acces += @{ nom = "Grafana"; args = "port-forward -n monitoring svc/monitoring-grafana 3000:80"; url = "http://localhost:3000" }
}
foreach ($a in $acces) {
    $p = Start-Process kubectl -ArgumentList $a.args -WindowStyle Minimized -PassThru
    $pids += $p.Id
}
# Tableau de bord Kubernetes : minikube ouvre lui-même le navigateur
$p = Start-Process minikube -ArgumentList "dashboard" -WindowStyle Minimized -PassThru
$pids += $p.Id
$pids | Set-Content $fichierPid

Start-Sleep -Seconds 5
foreach ($a in $acces) { Start-Process $a.url }
if ($Jenkins) { Start-Process "http://localhost:8090" }

# --- 4. Résumé ------------------------------------------------------------------------------
Etape "Tout est prêt"
foreach ($a in $acces) { Write-Host ("  {0,-22} {1}" -f $a.nom, $a.url) }
Write-Host ("  {0,-22} {1}" -f "Kubernetes", "s'ouvre tout seul (namespace « gardien » en haut)")
if ($Jenkins) { Write-Host ("  {0,-22} {1}" -f "Jenkins", "http://localhost:8090") }
Write-Host ("  {0,-22} {1}" -f "AWS local", "https://app.localstack.cloud → LocalStack Instances → Resource Browser")
if ($monitoring) {
    $b64 = kubectl get secret grafana-admin -n monitoring -o jsonpath="{.data.admin-password}"
    if ($b64) { Write-Host ("  {0,-22} admin / {1}" -f "Grafana (compte)", [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))) }
}
Write-Host "`nLes accès tournent dans des fenêtres réduites. Pour les fermer : .\scripts\demarrer.ps1 -Arreter" -ForegroundColor Green
Write-Host "Si une page ne répond plus (pod redémarré), relancez simplement .\scripts\demarrer.ps1" -ForegroundColor Green

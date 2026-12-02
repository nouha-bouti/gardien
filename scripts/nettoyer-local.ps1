<#
  Arrête et nettoie TOUT ce qui tourne en local (rien n'est payant, mais ça libère la RAM et le disque).

    .\scripts\nettoyer-local.ps1            arrête compose, Jenkins, supprime le namespace gardien de Minikube
    .\scripts\nettoyer-local.ps1 -Tout      + supprime les volumes (base, Jenkins), Terraform LocalStack et le cluster Minikube
#>
param([switch]$Tout)

$ErrorActionPreference = "Continue"
$racine = Split-Path -Parent $PSScriptRoot
Set-Location $racine
function Etape([string]$texte) { Write-Host "`n==> $texte" -ForegroundColor Cyan }

if ($Tout -and (Test-Path "infra/terraform/local/terraform.tfstate")) {
    Etape "Terraform LocalStack : destroy"
    terraform -chdir=infra/terraform/local destroy -auto-approve
}

Etape "docker compose (application + LocalStack)"
if ($Tout) { docker compose down -v } else { docker compose down }

Etape "Jenkins local"
if ($Tout) { docker compose -f ci/jenkins/docker-compose.yml down -v } else { docker compose -f ci/jenkins/docker-compose.yml down }

minikube status *> $null
if ($LASTEXITCODE -eq 0) {
    Etape "Minikube"
    kubectl delete namespace gardien --ignore-not-found
    helm uninstall monitoring -n monitoring 2>$null
    kubectl delete namespace monitoring --ignore-not-found
    if ($Tout) { minikube delete } else { minikube stop }
}

Etape "Images et conteneurs inutiles"
docker image prune -f | Out-Null
docker ps -a --format "table {{.Names}}\t{{.Status}}"
Write-Host "`nNettoyage terminé." -ForegroundColor Green

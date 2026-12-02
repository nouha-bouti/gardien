<#
  Terraform contre LocalStack : crée sur le PC, à 0 $, les mêmes services qu'AWS
  (SQS, DynamoDB, S3, 5 Lambda, EventBridge, SNS, alarmes) avec le module infra/terraform/modules/services.

    .\scripts\terraform-local.ps1             build des Lambda + init + apply + test de la chaîne d'alerte
    .\scripts\terraform-local.ps1 -Detruire   terraform destroy

  Prérequis : Terraform installé, LocalStack démarré (docker compose up -d localstack), profil AWS CLI « localstack ».
  Les ressources s'appellent gardien-tf-* : elles ne gênent pas celles de init.sh (gardien-*).
#>
param([switch]$Detruire)

$ErrorActionPreference = "Continue"
$racine = Split-Path -Parent $PSScriptRoot
Set-Location $racine
$dossier = "infra/terraform/local"

function Etape([string]$texte) { Write-Host "`n==> $texte" -ForegroundColor Cyan }
function Echec([string]$message) { Write-Host "ÉCHEC : $message" -ForegroundColor Red; exit 1 }
function Verifier([string]$message) { if ($LASTEXITCODE -ne 0) { Echec $message } }

Etape "Vérifications"
if (-not (Get-Command terraform -ErrorAction SilentlyContinue)) { Echec "Terraform n'est pas installé (winget install Hashicorp.Terraform)" }
if (-not (Get-Command aws -ErrorAction SilentlyContinue)) { Echec "AWS CLI n'est pas installé" }
terraform version | Select-Object -First 1
aws --profile localstack sts get-caller-identity --output text *> $null
Verifier "LocalStack ne répond pas : docker compose up -d localstack (et le profil AWS CLI « localstack »)"

# Le jeton interne vient du .env, passé à Terraform par une variable d'environnement (pas dans l'historique)
$ligne = Get-Content .env -ErrorAction SilentlyContinue | Where-Object { $_ -match '^\s*INTERNE_TOKEN\s*=' } | Select-Object -First 1
if ($ligne) { $env:TF_VAR_interne_token = ($ligne -split '=', 2)[1].Trim() }

if ($Detruire) {
    Etape "terraform destroy (LocalStack)"
    terraform "-chdir=$dossier" destroy -auto-approve
    Verifier "terraform destroy"
    exit 0
}

Etape "Paquets des Lambda (python lambdas/build.py)"
python lambdas/build.py
Verifier "construction des .zip des Lambda"

Etape "terraform init"
terraform "-chdir=$dossier" init -input=false
Verifier "terraform init"

Etape "terraform fmt + validate"
terraform -chdir=infra/terraform fmt -recursive -check
if ($LASTEXITCODE -ne 0) { Write-Host "  (mise en forme corrigée avec terraform fmt -recursive)" -ForegroundColor Yellow; terraform -chdir=infra/terraform fmt -recursive | Out-Null }
terraform "-chdir=$dossier" validate
Verifier "terraform validate"

Etape "terraform plan + apply (1 à 3 minutes : LocalStack prépare les Lambda)"
terraform "-chdir=$dossier" apply -auto-approve -input=false
Verifier "terraform apply"

Etape "Test : alerte SNS -> Lambda gardien-tf-incident -> DynamoDB + S3"
$topic = (terraform "-chdir=$dossier" output -json services | Out-String | ConvertFrom-Json).alertes
aws --profile localstack sns publish --topic-arn $topic --message "Test Terraform : CPU 95 %" | Out-Null
Verifier "sns publish"
$n = 0
for ($i = 0; $i -lt 20 -and $n -eq 0; $i++) {
    Start-Sleep -Seconds 3
    $n = [int](aws --profile localstack dynamodb scan --table-name gardien-tf-incidents --select COUNT --query Count --output text)
}
if ($n -gt 0) { Write-Host "  OK  $n incident(s) dans gardien-tf-incidents" -ForegroundColor Green }
else { Write-Host "  KO  pas d'incident (docker compose logs localstack)" -ForegroundColor Red }
aws --profile localstack s3 ls s3://gardien-tf-rapports-local --recursive

Etape "Ressources créées par Terraform"
terraform "-chdir=$dossier" state list
Write-Host "`nPour tout supprimer : .\scripts\terraform-local.ps1 -Detruire" -ForegroundColor Green

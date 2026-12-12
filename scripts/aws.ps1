# Lance les scripts AWS de Gardien depuis PowerShell (Windows) : ils sont écrits en bash
# (les mêmes que sur le Mac de Nouha) et tournent ici dans Git Bash, installé avec Git.
#
#   .\scripts\aws.ps1 demarrer                 = bash scripts/aws-demarrer.sh (EKS + Jenkins, qui déploie)
#   .\scripts\aws.ps1 demarrer --monitoring    = + Prometheus et Grafana
#   .\scripts\aws.ps1 arreter                  = fin de l'essai (détruit la session, garde le socle)
#   .\scripts\aws.ps1 etat                     = budget estimé + ce qui coûte
#   .\scripts\aws.ps1 etat --corriger 7.40     = recaler sur « Used $ » du Learner Lab
#
# Rôle AWS : LabRole uniquement (Learner Lab). Aucune clé AWS dans les fichiers du projet.
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet("demarrer", "arreter", "etat", "cleanup")]
    [string]$Action,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Options
)

$bash = @(
    "$env:ProgramFiles\Git\bin\bash.exe",
    "${env:ProgramFiles(x86)}\Git\bin\bash.exe",
    "$env:LOCALAPPDATA\Programs\Git\bin\bash.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $bash) {
    Write-Host "Git Bash introuvable : installez Git pour Windows (https://git-scm.com/download/win)" -ForegroundColor Red
    exit 1
}

$racine = Split-Path -Parent $PSScriptRoot
$script = if ($Action -eq "cleanup") { "scripts/cleanup.sh" } else { "scripts/aws-$Action.sh" }
Push-Location $racine
try {
    & $bash $script @Options
    exit $LASTEXITCODE
} finally {
    Pop-Location
}

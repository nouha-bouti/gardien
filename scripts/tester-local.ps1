<#
  Test de bout en bout de Gardien EN LOCAL (docker compose OU Minikube avec port-forward).

    .\scripts\tester-local.ps1                       site sur http://localhost:8080
    .\scripts\tester-local.ps1 -AvecIncident         + chaîne SNS -> Lambda incident -> DynamoDB + S3 (LocalStack)
    .\scripts\tester-local.ps1 -Site http://localhost:9999

  Ce que le script vérifie :
    1. l'API répond (sondes /api/vivant et /api/sante)
    2. une mission complète passe par SQS -> worker -> gardien (autorisée, en pause, bloquée)
    3. les décisions sont écrites dans le journal d'audit DynamoDB (/api/audit)
    4. (option) une alerte publiée sur SNS crée un incident et un rapport JSON
#>
param([string]$Site = "http://localhost:8080", [string]$Email = "demo@gardien.local", [switch]$AvecIncident)

$ErrorActionPreference = "Continue"
$script:erreurs = 0
function Etape([string]$texte) { Write-Host "`n==> $texte" -ForegroundColor Cyan }
function Ok([string]$texte) { Write-Host "  OK  $texte" -ForegroundColor Green }
function Ko([string]$texte) { Write-Host "  KO  $texte" -ForegroundColor Red; $script:erreurs++ }
$entetes = @{ "X-Dev-Email" = $Email }

function Appel([string]$methode, [string]$chemin, $corps = $null) {
    $p = @{ Method = $methode; Uri = "$Site$chemin"; Headers = $entetes; TimeoutSec = 15 }
    if ($null -ne $corps) {
        $p.ContentType = "application/json; charset=utf-8"
        $p.Body = [Text.Encoding]::UTF8.GetBytes(($corps | ConvertTo-Json -Compress))
    }
    try { return Invoke-RestMethod @p } catch { Ko "$methode $chemin : $($_.Exception.Message)"; return $null }
}

# --- 1. Sondes -------------------------------------------------------------------------
Etape "1. L'API répond ($Site)"
$vivant = Appel GET "/api/vivant"
if ($vivant) { Ok "/api/vivant (sonde liveness)" }
$sante = Appel GET "/api/sante"
if ($sante) { Ok "/api/sante (sonde readiness : base de données joignable)" }
if (-not $sante) { Write-Host "Le site ne répond pas : docker compose up -d (ou le port-forward Minikube) est-il lancé ?" -ForegroundColor Yellow; exit 1 }

# --- 2. Mission ------------------------------------------------------------------------
Etape "2. Mission complète (SQS -> worker -> gardien)"
$avant = Appel GET "/api/etat"
$nAvant = if ($avant) { @($avant.journal).Count } else { 0 }
$r = Appel POST "/api/missions" @{ texte = "Réapprovisionne le magasin pour l'hiver" }
if ($r) { Ok "mission $($r.mission_id) envoyée dans la file" }

$etat = $null
for ($i = 0; $i -lt 45; $i++) {
    Start-Sleep -Seconds 2
    $etat = Appel GET "/api/etat"
    if ($etat -and $etat.statut -eq "pret" -and @($etat.journal).Count -gt $nAvant) { break }
}
if ($etat -and @($etat.journal).Count -gt $nAvant) {
    $nouvelles = @($etat.journal) | Select-Object -Skip $nAvant
    $parDecision = $nouvelles | Group-Object decision | ForEach-Object { "$($_.Name)=$($_.Count)" }
    Ok "$(@($nouvelles).Count) actions jugées par le gardien : $($parDecision -join ', ')"
    Ok "en attente de validation (QR code) : $($etat.compteurs.en_attente)"
} else {
    Ko "aucune action après 90 s : regardez les logs du worker (docker compose logs worker / kubectl logs -n gardien deploy/worker)"
}

# --- 3. Audit DynamoDB --------------------------------------------------------------------
Etape "3. Journal d'audit (DynamoDB dans LocalStack)"
$audit = Appel GET "/api/audit?limite=10"
if ($audit -and $audit.actif -and @($audit.lignes).Count -gt 0) {
    Ok "$(@($audit.lignes).Count) lignes lues dans la table $($audit.table) ; dernière : $($audit.lignes[0].type)"
} elseif ($audit -and -not $audit.actif) {
    Ko "audit désactivé (DYNAMODB_TABLE vide)"
} else {
    Ko "pas de ligne d'audit : LocalStack est-il démarré ? (docker compose ps localstack)"
}

# --- 4. Incident (option) -------------------------------------------------------------------
if ($AvecIncident) {
    Etape "4. Alerte SNS -> Lambda incident -> DynamoDB + S3 (LocalStack)"
    $topic = "arn:aws:sns:us-east-1:000000000000:gardien-alertes"
    $marque = "test-$(Get-Date -Format 'HHmmss')"
    aws --profile localstack sns publish --topic-arn $topic --message "Test $marque : CPU 93 %" | Out-Null
    if ($LASTEXITCODE -ne 0) { Ko "aws --profile localstack sns publish a échoué (profil localstack configuré ?)" }
    else {
        Ok "alerte publiée ($marque)"
        $trouve = $false
        for ($i = 0; $i -lt 20 -and -not $trouve; $i++) {
            Start-Sleep -Seconds 3
            $scan = aws --profile localstack dynamodb scan --table-name gardien-incidents --output json | Out-String | ConvertFrom-Json
            $trouve = @($scan.Items | Where-Object { $_.raison.S -like "*$marque*" }).Count -gt 0
        }
        if ($trouve) { Ok "incident enregistré dans gardien-incidents" } else { Ko "incident introuvable (1er appel Lambda lent ? relancez ; sinon docker compose logs localstack)" }
        $rapports = aws --profile localstack s3 ls s3://gardien-rapports --recursive
        if ($rapports) { Ok "rapports JSON dans s3://gardien-rapports : $(@($rapports).Count)" } else { Ko "aucun rapport dans s3://gardien-rapports" }
    }
}

# --- Bilan ----------------------------------------------------------------------------------
Write-Host ""
if ($script:erreurs -eq 0) { Write-Host "TOUT EST BON" -ForegroundColor Green; exit 0 }
Write-Host "$($script:erreurs) problème(s) : voir les lignes KO ci-dessus" -ForegroundColor Red
exit 1

<#
  Test de charge pour montrer le HPA (étape 7 de l'énoncé).
    .\scripts\test-charge.ps1             lance la charge (un pod qui interroge l'api en boucle)
    .\scripts\test-charge.ps1 -Arreter    arrête la charge
  Dans un autre terminal, regarder le HPA réagir :
    kubectl get hpa -n gardien -w
#>
param([switch]$Arreter, [int]$Paralleles = 8)
$ErrorActionPreference = "Continue"

if ($Arreter) {
    kubectl delete pod charge -n gardien --ignore-not-found
    Write-Host "Charge arrêtée. Le HPA redescendra au minimum après environ 5 minutes."
    exit 0
}

# Pod busybox DANS le cluster : $Paralleles boucles qui demandent l'état du magasin (lecture de la base)
$boucle = "for i in `$(seq $Paralleles); do (while true; do wget -q -O /dev/null --header 'X-Dev-Email: demo@gardien.local' http://api:8000/api/etat; done) & done; wait"
kubectl delete pod charge -n gardien --ignore-not-found | Out-Null
kubectl run charge -n gardien --image=busybox:1.36 --restart=Never -- sh -c $boucle
if ($LASTEXITCODE -ne 0) { Write-Host "ÉCHEC du lancement de la charge" -ForegroundColor Red; exit 1 }
Write-Host "Charge lancée ($Paralleles boucles). Suivre : kubectl get hpa -n gardien -w   puis : kubectl top pods -n gardien" -ForegroundColor Green
Write-Host "Arrêter : .\scripts\test-charge.ps1 -Arreter"

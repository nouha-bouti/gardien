#!/bin/bash
# Test de charge pour montrer le HPA et l'alarme CPU (Mac / Git Bash). Même chose que test-charge.ps1.
#
#   bash scripts/test-charge.sh            lance la charge (un pod qui interroge l'api en boucle)
#   bash scripts/test-charge.sh --arreter  arrête la charge
#   bash scripts/test-charge.sh --aws      la même chose sur EKS (kubeconfig de .aws-rendu)
#
# Dans un autre terminal :  kubectl get hpa -n gardien -w
set -uo pipefail
cd "$(dirname "$0")/.."
PARALLELES=8
ARRETER=0
AWS=""
for a in "$@"; do
  case "$a" in
    --arreter) ARRETER=1 ;;
    --aws) export KUBECONFIG="$(pwd)/.aws-rendu/kubeconfig"; AWS=" --aws" ;;
    *) echo "Option inconnue : $a (options : --arreter, --aws)"; exit 2 ;;
  esac
done

if [ "$ARRETER" -eq 1 ]; then
  kubectl delete pod charge -n gardien --ignore-not-found
  echo "Charge arrêtée. Le HPA redescendra au minimum après environ 5 minutes."
  exit 0
fi

BOUCLE="for i in \$(seq $PARALLELES); do (while true; do wget -q -O /dev/null --header 'X-Dev-Email: demo@gardien.local' http://api:8000/api/etat; done) & done; wait"
kubectl delete pod charge -n gardien --ignore-not-found > /dev/null
kubectl run charge -n gardien --image=busybox:1.36 --restart=Never -- sh -c "$BOUCLE" || { echo "ÉCHEC du lancement de la charge"; exit 1; }
echo "Charge lancée ($PARALLELES boucles). Suivre : kubectl get hpa -n gardien -w   puis : kubectl top pods -n gardien"
echo "Arrêter : bash scripts/test-charge.sh --arreter$AWS"

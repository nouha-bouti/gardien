#!/bin/bash
# FIN DU PROJET : supprime TOUT Gardien sur AWS (session + socle). Mac (Terminal) ou Windows (Git Bash).
#
#   bash scripts/cleanup.sh            session + socle (VPC, ECR, SQS, DynamoDB, S3, Lambda, SNS, budget)
#   bash scripts/cleanup.sh --tout     + le bucket d'état Terraform et la table de verrous
#
# Entre deux essais, NE PAS utiliser ce script : bash scripts/aws-arreter.sh suffit (garde le socle).
set -uo pipefail
source "$(dirname "$0")/aws-commun.sh"
cd "$RACINE"
TOUT=${1:-}

titre "SUPPRESSION COMPLÈTE DE GARDIEN SUR AWS"
verifier_outils aws terraform kubectl
verifier_identite
printf 'Tout supprimer dans le compte %s (images ECR, données, alertes budget comprises) ? Taper « oui » : ' "$COMPTE"
read -r REPONSE
[ "$REPONSE" = "oui" ] || { echo "Annulé."; exit 0; }

etape "1. Couche SESSION"
bash "$RACINE/scripts/aws-arreter.sh" || echec "arrêt de la session (relancer ce script)"

etape "2. Couche SOCLE"
if aws s3api head-bucket --bucket "$ETAT_BUCKET" > /dev/null 2>&1; then
  [ -f lambdas/build/budget.zip ] || "$PY" lambdas/build.py
  export TF_VAR_interne_token=suppression
  tf_init socle
  essayer tf socle destroy -auto-approve -input=false > "$RENDU/socle-destroy.log" 2>&1 \
    || { tail -30 "$RENDU/socle-destroy.log"; echec "terraform destroy (socle) : relancer ce script"; }
  grep -E "^Destroy complete" "$RENDU/socle-destroy.log" | tail -1
else
  avert "pas de bucket d'état : socle déjà supprimé ?"
fi

if [ "$TOUT" = "--tout" ]; then
  etape "3. État Terraform (bucket S3 versionné + table de verrous)"
  if aws s3api head-bucket --bucket "$ETAT_BUCKET" > /dev/null 2>&1; then
    # Bucket versionné : il faut supprimer toutes les versions avant le bucket
    for genre in Versions DeleteMarkers; do
      aws s3api list-object-versions --bucket "$ETAT_BUCKET" \
        --query "{Objects: $genre[].{Key:Key,VersionId:VersionId}}" --output json > "$RENDU/versions.json"
      grep -q '"Key"' "$RENDU/versions.json" && aws s3api delete-objects --bucket "$ETAT_BUCKET" --delete "file://$RENDU/versions.json" > /dev/null
    done
    aws s3api delete-bucket --bucket "$ETAT_BUCKET" && ok "bucket $ETAT_BUCKET supprimé"
  fi
  aws dynamodb delete-table --table-name "$TABLE_VERROUS" > /dev/null 2>&1 && ok "table $TABLE_VERROUS supprimée"
  rm -rf infra/terraform/etat/terraform.tfstate* infra/terraform/etat/.terraform
fi

titre "VÉRIFICATION"
ce_qui_coute
echo
echo "Si tout est à 0 : plus rien ne coûte. Sinon, supprimer le reste dans la console AWS."

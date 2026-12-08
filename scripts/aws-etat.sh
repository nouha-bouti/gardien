#!/bin/bash
# Où en est le budget AWS ? Qu'est-ce qui tourne ? Mac (Terminal) ou Windows (Git Bash).
#
#   bash scripts/aws-etat.sh                    estimation du budget + ce qui coûte en ce moment
#   bash scripts/aws-etat.sh --corriger 7.40    recaler l'estimation sur « Used $ » du Learner Lab
#   bash scripts/aws-etat.sh --test-email       envoyer un email de test (vérifier les abonnements)
#   bash scripts/aws-etat.sh --jenkins          adresse et mot de passe de Jenkins (ne pas faire de capture !)
#
# L'estimation vient de la Lambda « gardien-budget » (lancée toutes les heures, email tous les 5 $).
# Le chiffre officiel reste celui du panneau du Learner Lab.
set -uo pipefail
source "$(dirname "$0")/aws-commun.sh"
cd "$RACINE"

verifier_outils aws
verifier_identite

case "${1:-}" in
  --corriger)
    [[ "${2:-}" =~ ^[0-9]+([.][0-9]+)?$ ]] || echec "usage : bash scripts/aws-etat.sh --corriger 7.40  (montant « Used \$ » du Learner Lab)"
    aws lambda invoke --function-name "$PROJET-budget" --cli-binary-format raw-in-base64-out \
      --payload "{\"action\":\"corriger\",\"total\":$2}" "$RENDU/budget.json" > /dev/null || echec "Lambda gardien-budget introuvable (socle pas encore créé ?)"
    ok "estimation recalée à $2 \$ (les paliers déjà passés ne seront pas renvoyés)"
    ;;
  --test-email)
    aws lambda invoke --function-name "$PROJET-budget" --cli-binary-format raw-in-base64-out \
      --payload '{"action":"test"}' "$RENDU/budget.json" > /dev/null || echec "Lambda gardien-budget introuvable"
    ok "email de test envoyé (seulement aux adresses qui ont confirmé l'abonnement)"
    ;;
  --jenkins)
    tf_init session
    ADR=$(tf session output -raw jenkins_adresse 2> /dev/null)
    [ -n "$ADR" ] || echec "pas de Jenkins dans la session (bash scripts/aws-demarrer.sh --jenkins)"
    echo "Jenkins      : $ADR"
    echo "Utilisateur  : admin"
    echo "Mot de passe : $(tf session output -raw jenkins_mot_de_passe)"
    exit 0
    ;;
  "") ;;
  *) echo "Option inconnue : $1"; exit 2 ;;
esac

titre "BUDGET (estimation)"
estimation_budget
titre "CE QUI TOURNE"
ce_qui_coute
if cluster_existe; then
  echo
  echo "Session EN COURS (cluster $CLUSTER). À la fin de l'essai : bash scripts/aws-arreter.sh"
  if [ -f "$KUBECONFIG" ]; then
    LB=$(kubectl get svc web -n "$NAMESPACE" -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2> /dev/null)
    [ -n "$LB" ] && echo "Site : http://$LB"
  fi
else
  echo
  echo "Aucune session : seul le socle existe (quelques centimes par mois)."
fi

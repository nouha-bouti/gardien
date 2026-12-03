#!/usr/bin/env bash
# =============================================================================
#  Test de bout en bout de Gardien EN LOCAL (docker compose OU Minikube avec
#  port-forward). Version Mac / Linux de scripts/tester-local.ps1.
#
#    ./scripts/tester-local.sh                        site sur http://localhost:8080
#    ./scripts/tester-local.sh --avec-incident        + chaîne SNS -> Lambda incident -> DynamoDB + S3 (LocalStack)
#    ./scripts/tester-local.sh --site http://localhost:9999
#
#  Ce que le script vérifie :
#    1. l'API répond (sondes /api/vivant et /api/sante)
#    2. une mission complète passe par SQS -> worker -> gardien (autorisée, en pause, bloquée)
#    3. les décisions sont écrites dans le journal d'audit DynamoDB (/api/audit)
#    4. (option) une alerte publiée sur SNS crée un incident et un rapport JSON
#
#  Besoins : curl, python3 (ou python), aws (profil localstack) pour l'option.
# =============================================================================

SITE="http://localhost:8080"
EMAIL="demo@gardien.local"
AVEC_INCIDENT=0

while [ $# -gt 0 ]; do
  case "$1" in
    --avec-incident|-AvecIncident) AVEC_INCIDENT=1 ;;
    --site|-Site)   SITE="$2"; shift ;;
    --email|-Email) EMAIL="$2"; shift ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "Option inconnue : $1 (voir --help)"; exit 2 ;;
  esac
  shift
done

ERREURS=0
BLEU=$'\033[36m'; VERT=$'\033[32m'; ROUGE=$'\033[31m'; JAUNE=$'\033[33m'; FIN=$'\033[0m'
etape() { printf '\n%s==> %s%s\n' "$BLEU" "$1" "$FIN"; }
ok()    { printf '%s  OK  %s%s\n' "$VERT" "$1" "$FIN"; }
ko()    { printf '%s  KO  %s%s\n' "$ROUGE" "$1" "$FIN"; ERREURS=$((ERREURS + 1)); }

PY=$(command -v python3 || command -v python)
if [ -z "$PY" ]; then echo "python3 introuvable : activez le venv (source .venv/bin/activate)"; exit 1; fi

# appel METHODE CHEMIN [CORPS_JSON]
# Affiche la réponse JSON. En cas d'erreur : message KO sur stderr et code retour 1
# (l'appelant compte l'erreur, car $(...) tourne dans un sous-shell).
appel() {
  local methode="$1" chemin="$2" corps="$3" reponse
  if [ -n "$corps" ]; then
    reponse=$(curl -sS -f --max-time 15 -X "$methode" -H "X-Dev-Email: $EMAIL" \
      -H "Content-Type: application/json; charset=utf-8" --data-binary "$corps" "$SITE$chemin" 2>&1)
  else
    reponse=$(curl -sS -f --max-time 15 -X "$methode" -H "X-Dev-Email: $EMAIL" "$SITE$chemin" 2>&1)
  fi
  if [ $? -ne 0 ]; then
    printf '%s  KO  %s %s : %s%s\n' "$ROUGE" "$methode" "$chemin" "$reponse" "$FIN" >&2
    return 1
  fi
  printf '%s' "$reponse"
}

# --- 1. Sondes -------------------------------------------------------------------------
etape "1. L'API répond ($SITE)"
if appel GET "/api/vivant" >/dev/null; then ok "/api/vivant (sonde liveness)"; else ERREURS=$((ERREURS + 1)); fi
if appel GET "/api/sante" >/dev/null; then
  ok "/api/sante (sonde readiness : base de données joignable)"
else
  ERREURS=$((ERREURS + 1))
  printf '%sLe site ne répond pas : docker compose up -d (ou le port-forward Minikube) est-il lancé ?%s\n' "$JAUNE" "$FIN"
  exit 1
fi

# --- 2. Mission ------------------------------------------------------------------------
etape "2. Mission complète (SQS -> worker -> gardien)"

# Lit un JSON « état » sur stdin ; $1 = nombre d'actions avant.
# Affiche 3 lignes : nombre de nouvelles actions, décompte par décision, en_attente.
resume_etat() {
  "$PY" -c '
import sys, json, collections
n = int(sys.argv[1])
try:
    d = json.load(sys.stdin)
except Exception:
    print(0); print(""); print(0); sys.exit()
nouv = (d.get("journal") or [])[n:]
dec = collections.Counter(str(a.get("decision") if isinstance(a, dict) else a) for a in nouv)
print(len(nouv))
print(", ".join(f"{k}={v}" for k, v in sorted(dec.items())))
print((d.get("compteurs") or {}).get("en_attente", 0))
' "$1"
}

# Lit un JSON « état » sur stdin ; code 0 si statut == "pret" et plus de $1 actions.
etat_pret() {
  "$PY" -c '
import sys, json
n = int(sys.argv[1])
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
sys.exit(0 if d.get("statut") == "pret" and len(d.get("journal") or []) > n else 1)
' "$1"
}

N_AVANT=0
if AVANT=$(appel GET "/api/etat"); then
  N_AVANT=$(printf '%s' "$AVANT" | resume_etat 0 | sed -n 1p)
else
  ERREURS=$((ERREURS + 1))
fi

CORPS='{"texte": "Réapprovisionne le magasin pour l'\''hiver"}'
if R=$(appel POST "/api/missions" "$CORPS"); then
  MISSION=$(printf '%s' "$R" | "$PY" -c 'import sys, json; print(json.load(sys.stdin).get("mission_id", "?"))' 2>/dev/null)
  ok "mission $MISSION envoyée dans la file"
else
  ERREURS=$((ERREURS + 1))
fi

ETAT=""
for i in $(seq 1 45); do
  sleep 2
  ETAT=$(appel GET "/api/etat" 2>/dev/null) || continue
  if printf '%s' "$ETAT" | etat_pret "$N_AVANT"; then break; fi
done

RES=$(printf '%s' "$ETAT" | resume_etat "$N_AVANT")
NB=$(printf '%s\n' "$RES" | sed -n 1p)
PAR_DECISION=$(printf '%s\n' "$RES" | sed -n 2p)
EN_ATTENTE=$(printf '%s\n' "$RES" | sed -n 3p)
if [ "${NB:-0}" -gt 0 ]; then
  ok "$NB actions jugées par le gardien : $PAR_DECISION"
  ok "en attente de validation (QR code) : $EN_ATTENTE"
else
  ko "aucune action après 90 s : regardez les logs du worker (docker compose logs worker / kubectl logs -n gardien deploy/worker)"
fi

# --- 3. Audit DynamoDB --------------------------------------------------------------------
etape "3. Journal d'audit (DynamoDB dans LocalStack)"
if AUDIT=$(appel GET "/api/audit?limite=10"); then
  INFO=$(printf '%s' "$AUDIT" | "$PY" -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    d = {}
l = d.get("lignes") or []
print("1" if d.get("actif") else "0")
print(len(l))
print(d.get("table", ""))
print(l[0].get("type", "") if l and isinstance(l[0], dict) else "")
')
  ACTIF=$(printf '%s\n' "$INFO" | sed -n 1p)
  NB_LIGNES=$(printf '%s\n' "$INFO" | sed -n 2p)
  TABLE=$(printf '%s\n' "$INFO" | sed -n 3p)
  DERNIER=$(printf '%s\n' "$INFO" | sed -n 4p)
  if [ "$ACTIF" = "1" ] && [ "${NB_LIGNES:-0}" -gt 0 ]; then
    ok "$NB_LIGNES lignes lues dans la table $TABLE ; dernière : $DERNIER"
  elif [ "$ACTIF" = "0" ]; then
    ko "audit désactivé (DYNAMODB_TABLE vide)"
  else
    ko "pas de ligne d'audit : LocalStack est-il démarré ? (docker compose ps localstack)"
  fi
else
  ERREURS=$((ERREURS + 1))
  ko "pas de ligne d'audit : LocalStack est-il démarré ? (docker compose ps localstack)"
fi

# --- 4. Incident (option) -------------------------------------------------------------------
if [ "$AVEC_INCIDENT" -eq 1 ]; then
  etape "4. Alerte SNS -> Lambda incident -> DynamoDB + S3 (LocalStack)"
  TOPIC="arn:aws:sns:us-east-1:000000000000:gardien-alertes"
  MARQUE="test-$(date +%H%M%S)"
  if ! aws --profile localstack sns publish --topic-arn "$TOPIC" --message "Test $MARQUE : CPU 93 %" >/dev/null; then
    ko "aws --profile localstack sns publish a échoué (profil localstack configuré ?)"
  else
    ok "alerte publiée ($MARQUE)"
    TROUVE=0
    for i in $(seq 1 20); do
      sleep 3
      if aws --profile localstack dynamodb scan --table-name gardien-incidents --output json 2>/dev/null | "$PY" -c '
import sys, json
m = sys.argv[1]
try:
    items = json.load(sys.stdin).get("Items", [])
except Exception:
    sys.exit(1)
sys.exit(0 if any(m in (it.get("raison", {}).get("S", "")) for it in items) else 1)
' "$MARQUE"; then
        TROUVE=1
        break
      fi
    done
    if [ "$TROUVE" -eq 1 ]; then
      ok "incident enregistré dans gardien-incidents"
    else
      ko "incident introuvable (1er appel Lambda lent ? relancez ; sinon docker compose logs localstack)"
    fi
    RAPPORTS=$(aws --profile localstack s3 ls s3://gardien-rapports --recursive 2>/dev/null)
    if [ -n "$RAPPORTS" ]; then
      ok "rapports JSON dans s3://gardien-rapports : $(printf '%s\n' "$RAPPORTS" | wc -l | tr -d ' ')"
    else
      ko "aucun rapport dans s3://gardien-rapports"
    fi
  fi
fi

# --- Bilan ----------------------------------------------------------------------------------
echo ""
if [ "$ERREURS" -eq 0 ]; then printf '%sTOUT EST BON%s\n' "$VERT" "$FIN"; exit 0; fi
printf '%s%s problème(s) : voir les lignes KO ci-dessus%s\n' "$ROUGE" "$ERREURS" "$FIN"
exit 1
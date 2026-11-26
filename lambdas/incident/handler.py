"""Lambda « incident » : remédiation serverless (étape 6 du mini-projet).

Chaîne complète sur AWS :
  alarme CloudWatch (CPU des nœuds EKS > 75 %)  ->  topic SNS « gardien-alertes »  ->  cette Lambda

Pour chaque message reçu :
  1. lit l'alarme (nom, état, raison, métrique) ;
  2. écrit l'incident dans la table DynamoDB « gardien-incidents » ;
  3. sauvegarde un rapport JSON complet dans S3 (incidents/AAAA/MM/JJ/<id>.json) ;
  4. propose une action de remédiation dans le rapport.

Elle accepte aussi un simple texte publié à la main sur SNS, pour tester sans alarme :
  aws sns publish --topic-arn <arn> --message "CPU 92 %"

Variables : INCIDENTS_TABLE (table DynamoDB), RAPPORTS_BUCKET (bucket S3).
En local, LocalStack fournit automatiquement AWS_ENDPOINT_URL : boto3 lui parle sans rien changer.
"""

import datetime
import json
import os
import uuid
from decimal import Decimal

import boto3

TABLE = os.getenv("INCIDENTS_TABLE", "gardien-incidents")
BUCKET = os.getenv("RAPPORTS_BUCKET", "")

GRAVITE = {"ALARM": "critique", "OK": "resolu", "INSUFFICIENT_DATA": "information"}
REMEDIATION = {
    "CPUUtilization": "Vérifier la charge : kubectl top nodes, puis kubectl get hpa -n gardien. "
                      "Si le HPA est au maximum, augmenter max_size du groupe de nœuds EKS.",
    "default": "Consulter le tableau de bord Grafana et les logs : kubectl logs -n gardien deploy/api",
}


def lire_message(sns):
    """Transforme un message SNS en incident. Message d'alarme CloudWatch (JSON) ou texte libre."""
    texte = sns.get("Message", "")
    try:
        alarme = json.loads(texte)
    except (TypeError, ValueError):
        alarme = None

    if isinstance(alarme, dict) and "AlarmName" in alarme:
        declencheur = alarme.get("Trigger") or {}
        return {
            "source": "cloudwatch",
            "alarme": alarme["AlarmName"],
            "etat": alarme.get("NewStateValue", "ALARM"),
            "raison": str(alarme.get("NewStateReason", ""))[:500],
            "metrique": declencheur.get("MetricName", ""),
            "espace": declencheur.get("Namespace", ""),
            "seuil": declencheur.get("Threshold"),
            "survenu_le": alarme.get("StateChangeTime", ""),
        }, alarme
    return {
        "source": "manuel",
        "alarme": sns.get("Subject") or "test-manuel",
        "etat": "ALARM",
        "raison": str(texte)[:500],
        "metrique": "",
    }, {"message": texte}


def pour_dynamodb(valeurs):
    """DynamoDB refuse les float Python et les valeurs vides."""
    propre = {}
    for cle, v in valeurs.items():
        if v in (None, ""):
            continue
        propre[cle] = Decimal(str(v)) if isinstance(v, float) else v
    return propre


def handler(event, _context=None):
    table = boto3.resource("dynamodb").Table(TABLE)
    s3 = boto3.client("s3") if BUCKET else None
    ids = []

    for record in event.get("Records", []):
        incident, brut = lire_message(record.get("Sns", {}))
        maintenant = datetime.datetime.now(datetime.timezone.utc)
        incident.update({
            "id": f"{maintenant.strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:6]}",
            "horodatage": maintenant.isoformat(timespec="seconds"),
            "gravite": GRAVITE.get(incident["etat"], "information"),
            "remediation": REMEDIATION.get(incident.get("metrique"), REMEDIATION["default"]),
        })

        if s3:
            cle = f"incidents/{maintenant.strftime('%Y/%m/%d')}/{incident['id']}.json"
            rapport = {**incident, "message_complet": brut}
            s3.put_object(Bucket=BUCKET, Key=cle, ContentType="application/json",
                          Body=json.dumps(rapport, ensure_ascii=False, indent=2, default=str).encode())
            incident["rapport_s3"] = f"s3://{BUCKET}/{cle}"

        table.put_item(Item=pour_dynamodb(incident))
        print(json.dumps({"evenement": "incident", **incident}, ensure_ascii=False, default=str))
        ids.append(incident["id"])

    return {"incidents": ids}

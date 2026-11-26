"""Tests des Lambda avec un faux AWS (moto) et une fausse API.   python -m pytest lambdas/tests -q"""

import importlib.util
import json
import os
import sys
from pathlib import Path

import boto3
import pytest
from moto import mock_aws

ICI = Path(__file__).parent.parent
sys.path.insert(0, str(ICI / "commun"))
os.environ.update({"AWS_DEFAULT_REGION": "eu-west-3", "AWS_ACCESS_KEY_ID": "test", "AWS_SECRET_ACCESS_KEY": "test",
                   "EMAIL_EXPEDITEUR": "gardien@exemple.com", "INTERNE_TOKEN": "x",
                   "FICHIERS_BUCKET": "gardien-fichiers", "EMAIL_MODE": "ses"})

import outils  # noqa: E402


def charger(nom):
    spec = importlib.util.spec_from_file_location(f"lambda_{nom}", ICI / nom / "handler.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@pytest.fixture
def aws(monkeypatch):
    appels = []

    def fausse_api(methode, chemin, corps=None, delai=20):
        appels.append((methode, chemin, corps))
        if chemin == "/interne/rapport":
            return [{"id": 1, "nom": "Magasin Constantine Centre", "email_validateur": "manager@exemple.com",
                     "compteurs": {"autorise": 3, "pause": 1, "bloque": 2},
                     "lignes": [{"heure": "10:02", "titre": "Commander 1000 × huile 5L", "decision": "pause",
                                 "montant": 5_000_000, "regle": "Montant supérieur à 500 000 DA"},
                                {"heure": "10:03", "titre": "Modifier le prix · huile 5L → 3000 DA",
                                 "decision": "bloque", "montant": None, "regle": "Vente à perte : 3000 DA ≤ 5000"}]}]
        if chemin == "/interne/catalogue":
            return {"lignes_importees": 1, "produits": 1, "erreurs": []}
        return {"ok": True, "expirees": 0}

    monkeypatch.setattr(outils, "appel_api", fausse_api)
    with mock_aws():
        boto3.client("s3").create_bucket(Bucket="gardien-fichiers",
                                         CreateBucketConfiguration={"LocationConstraint": "eu-west-3"})
        boto3.client("ses").verify_email_identity(EmailAddress="gardien@exemple.com")
        yield appels


def emails_envoyes():
    from moto.backends import get_backend
    return get_backend("ses")["123456789012"]["eu-west-3"].sent_messages


def test_notification(aws):
    message = {"jeton": "abc", "magasin": "Magasin Constantine Centre", "destinataire": "manager@exemple.com",
               "titre": "Commander 1000 × huile 5L", "montant": 5_000_000, "regle": "Montant supérieur à 500 000 DA",
               "lien": "https://x.cloudfront.net/telephone.html?jeton=abc"}
    r = charger("notifications").handler({"Records": [{"messageId": "1", "body": json.dumps(message)}]})
    assert r == {"batchItemFailures": []}
    assert aws[-1][1] == "/interne/email-statut" and "SES" in aws[-1][2]["statut"]
    objets = boto3.client("s3").list_objects_v2(Bucket="gardien-fichiers")["Contents"]
    assert objets[0]["Key"].startswith("qr/") and "abc" not in objets[0]["Key"]
    assert len(emails_envoyes()) == 1


def test_notification_en_echec_renvoyee(aws):
    r = charger("notifications").handler({"Records": [{"messageId": "7", "body": "{pas du json"}]})
    assert r == {"batchItemFailures": [{"itemIdentifier": "7"}]}


def test_rapport_pdf(aws):
    r = charger("rapport").handler()
    assert r[0]["statut"].startswith("Email envoyé")
    cle = boto3.client("s3").list_objects_v2(Bucket="gardien-fichiers")["Contents"][0]["Key"]
    pdf = boto3.client("s3").get_object(Bucket="gardien-fichiers", Key=cle)["Body"].read()
    assert pdf.startswith(b"%PDF") and cle.startswith("rapports/magasin-1/")


def test_import_catalogue(aws):
    s3 = boto3.client("s3")
    s3.put_object(Bucket="gardien-fichiers", Key="magasin-2/test.csv",
                  Body="produit,stock,seuil_min,prix_vente,fournisseur,prix_achat\nlait 1L,1,2,3,Laiterie,2\n")
    event = {"Records": [{"s3": {"bucket": {"name": "gardien-fichiers"},
                                 "object": {"key": "magasin-2/test.csv", "size": 80}}}]}
    charger("import_catalogue").handler(event)
    methode, chemin, corps = aws[-1]
    assert chemin == "/interne/catalogue" and corps["magasin_id"] == 2 and "lait 1L" in corps["csv"]


def test_expiration(aws):
    assert charger("expiration").handler()["expirees"] == 0
    assert aws[-1][1] == "/interne/expirer"


# --- Lambda incident : alarme CloudWatch -> SNS -> Lambda -> DynamoDB + S3 -------------

@pytest.fixture
def aws_incident(monkeypatch):
    monkeypatch.setenv("INCIDENTS_TABLE", "gardien-incidents")
    monkeypatch.setenv("RAPPORTS_BUCKET", "gardien-rapports")
    with mock_aws():
        boto3.client("dynamodb").create_table(
            TableName="gardien-incidents", BillingMode="PAY_PER_REQUEST",
            AttributeDefinitions=[{"AttributeName": "id", "AttributeType": "S"}],
            KeySchema=[{"AttributeName": "id", "KeyType": "HASH"}])
        boto3.client("s3").create_bucket(Bucket="gardien-rapports",
                                         CreateBucketConfiguration={"LocationConstraint": "eu-west-3"})
        yield


def message_sns(texte, sujet=None):
    return {"Records": [{"EventSource": "aws:sns", "Sns": {"Message": texte, "Subject": sujet}}]}


def test_incident_alarme_cloudwatch(aws_incident):
    alarme = {"AlarmName": "gardien-cpu-noeuds", "NewStateValue": "ALARM",
              "NewStateReason": "Threshold Crossed: 1 datapoint [91.5] was greater than the threshold (75.0)",
              "StateChangeTime": "2026-11-26T10:00:00.000+0000",
              "Trigger": {"MetricName": "CPUUtilization", "Namespace": "AWS/EC2", "Threshold": 75.0}}
    [id_incident] = charger("incident").handler(message_sns(json.dumps(alarme)))["incidents"]

    item = boto3.resource("dynamodb").Table("gardien-incidents").get_item(Key={"id": id_incident})["Item"]
    assert item["alarme"] == "gardien-cpu-noeuds" and item["gravite"] == "critique"
    assert item["metrique"] == "CPUUtilization" and "kubectl" in item["remediation"]

    cle = item["rapport_s3"].split("gardien-rapports/")[1]
    rapport = json.loads(boto3.client("s3").get_object(Bucket="gardien-rapports", Key=cle)["Body"].read())
    assert cle.startswith("incidents/") and rapport["message_complet"]["AlarmName"] == "gardien-cpu-noeuds"


def test_incident_message_manuel(aws_incident):
    [id_incident] = charger("incident").handler(message_sns("CPU 92 %", "Test"))["incidents"]
    item = boto3.resource("dynamodb").Table("gardien-incidents").get_item(Key={"id": id_incident})["Item"]
    assert item["source"] == "manuel" and item["raison"] == "CPU 92 %"


def test_incident_retour_a_la_normale(aws_incident):
    alarme = {"AlarmName": "gardien-cpu-noeuds", "NewStateValue": "OK", "Trigger": {"MetricName": "CPUUtilization"}}
    [id_incident] = charger("incident").handler(message_sns(json.dumps(alarme)))["incidents"]
    item = boto3.resource("dynamodb").Table("gardien-incidents").get_item(Key={"id": id_incident})["Item"]
    assert item["gravite"] == "resolu"

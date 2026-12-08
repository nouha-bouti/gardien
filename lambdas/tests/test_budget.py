"""Tests de la Lambda « budget » (faux AWS avec moto).   python -m pytest lambdas/tests -q"""

import datetime
import importlib.util
from decimal import Decimal
from pathlib import Path

import boto3
import pytest
from moto import mock_aws

ICI = Path(__file__).parent.parent


def charger():
    spec = importlib.util.spec_from_file_location("lambda_budget", ICI / "budget" / "handler.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@pytest.fixture
def budget(monkeypatch):
    monkeypatch.setenv("AWS_DEFAULT_REGION", "us-east-1")
    monkeypatch.setenv("AWS_ACCESS_KEY_ID", "test")
    monkeypatch.setenv("AWS_SECRET_ACCESS_KEY", "test")
    monkeypatch.setenv("BUDGET_TABLE", "gardien-budget")
    monkeypatch.setenv("TOPIC_ARN", "")
    monkeypatch.setenv("DEJA_DEPENSE", "0")
    with mock_aws():
        boto3.client("dynamodb").create_table(
            TableName="gardien-budget", BillingMode="PAY_PER_REQUEST",
            AttributeDefinitions=[{"AttributeName": "id", "AttributeType": "S"}],
            KeySchema=[{"AttributeName": "id", "KeyType": "HASH"}])
        module = charger()
        emails = []
        monkeypatch.setattr(module, "publier", lambda sujet, message: emails.append((sujet, message)))
        yield module, emails


def il_y_a(heures):
    return (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=heures)).isoformat()


def ecrire_etat(total, passage_il_y_a, palier, actif_il_y_a=None):
    item = {"id": "estimation", "total": str(total), "dernier_passage": il_y_a(passage_il_y_a), "palier_envoye": palier}
    if actif_il_y_a is not None:
        item["actif_depuis"] = il_y_a(actif_il_y_a)
    boto3.resource("dynamodb").Table("gardien-budget").put_item(
        Item={k: (Decimal(v) if k == "total" else v) for k, v in item.items()})


def test_compte_vide_presque_gratuit(budget):
    module, _ = budget
    taux, lignes = module.taux_horaire()
    assert taux < 0.01
    assert any("Socle" in nom for nom, _ in lignes)


def test_instance_comptee(budget):
    module, _ = budget
    ec2 = boto3.client("ec2")
    image = ec2.describe_images()["Images"][0]["ImageId"]
    ec2.run_instances(ImageId=image, InstanceType="t3.medium", MinCount=2, MaxCount=2)
    taux, lignes = module.taux_horaire()
    assert sum(1 for nom, _ in lignes if nom.startswith("EC2 t3.medium")) == 2
    assert taux >= 2 * 0.0416


def test_premier_passage_sans_email(budget):
    module, emails = budget
    resultat = module.handler({})
    assert resultat["emails"] == []
    assert emails == []


def test_palier_de_5_dollars(budget, monkeypatch):
    module, emails = budget
    ecrire_etat(4.95, passage_il_y_a=1, palier=0)
    monkeypatch.setattr(module, "taux_horaire", lambda: (0.30, [("Cluster EKS gardien-eks", 0.10)]))
    resultat = module.handler({})
    assert resultat["total_estime"] == pytest.approx(5.25, abs=0.01)
    assert "palier" in resultat["emails"]
    assert "5 $" in emails[0][0]
    # Le même palier n'est pas renvoyé au passage suivant
    emails.clear()
    module.handler({})
    assert not any("consommés" in sujet for sujet, _ in emails)


def test_rappel_session_oubliee(budget, monkeypatch):
    module, emails = budget
    ecrire_etat(1.0, passage_il_y_a=1, palier=0, actif_il_y_a=5)
    monkeypatch.setattr(module, "taux_horaire", lambda: (0.28, [("Cluster EKS gardien-eks", 0.10)]))
    resultat = module.handler({})
    assert "rappel" in resultat["emails"]
    assert "tournent depuis" in emails[0][0]


def test_action_etat_ne_modifie_rien(budget, monkeypatch):
    module, emails = budget
    ecrire_etat(2.0, passage_il_y_a=1, palier=0)
    monkeypatch.setattr(module, "taux_horaire", lambda: (0.30, [("Cluster EKS gardien-eks", 0.10)]))
    resultat = module.handler({"action": "etat"})
    assert resultat["total_estime"] == pytest.approx(2.30, abs=0.01)
    item = boto3.resource("dynamodb").Table("gardien-budget").get_item(Key={"id": "estimation"})["Item"]
    assert float(item["total"]) == pytest.approx(2.0)
    assert emails == []



def test_corriger_recale_sur_le_learner_lab(budget):
    module, emails = budget
    resultat = module.handler({"action": "corriger", "total": 12.4})
    assert resultat["total_estime"] == 12.4
    item = boto3.resource("dynamodb").Table("gardien-budget").get_item(Key={"id": "estimation"})["Item"]
    assert int(item["palier_envoye"]) == 2      # 5 $ et 10 $ déjà passés : pas d'email pour eux
    assert emails == []
    module.handler({})                          # passage normal juste après : toujours pas d'email
    assert emails == []


def test_email_de_test(budget):
    module, emails = budget
    module.handler({"action": "test"})
    assert len(emails) == 1 and "test" in emails[0][0]

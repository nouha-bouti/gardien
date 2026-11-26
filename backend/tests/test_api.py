"""Tests de bout en bout : API + worker + base PostgreSQL + files SQS et DynamoDB (simulées par moto)."""

import boto3
import pytest
from fastapi.testclient import TestClient
from moto import mock_aws

import audit
import db
import files
import worker

INES = {"X-Dev-Email": "ines@exemple.com"}    # magasin 1
NOUHA = {"X-Dev-Email": "nouha@exemple.com"}  # magasin 2
INTERNE = {"X-Interne-Token": "jeton-interne-test"}


@pytest.fixture
def client():
    with mock_aws():
        sqs = boto3.client("sqs")
        for nom in ("missions", "notifications"):
            files.URLS[nom] = sqs.create_queue(QueueName=f"gardien-{nom}")["QueueUrl"]
        files._client = sqs
        boto3.client("dynamodb").create_table(
            TableName=audit.TABLE, BillingMode="PAY_PER_REQUEST",
            AttributeDefinitions=[{"AttributeName": "magasin", "AttributeType": "S"},
                                  {"AttributeName": "horodatage", "AttributeType": "S"}],
            KeySchema=[{"AttributeName": "magasin", "KeyType": "HASH"},
                       {"AttributeName": "horodatage", "KeyType": "RANGE"}])
        audit._table = None
        with db.transaction() as cur:
            cur.execute("DROP SCHEMA public CASCADE; CREATE SCHEMA public;")
        import api

        with TestClient(api.app) as c:
            yield c
        files._client = None
        audit._table = None


def faire_travailler_le_worker():
    """Ce que fait la boucle du worker sur EC2 : lire la file et traiter chaque mission."""
    for corps, recu in files.recevoir("missions", attente=0, nombre=10):
        worker.traiter_en_securite(int(corps["mission_id"]))
        files.supprimer("missions", recu)


def notifications():
    return [corps for corps, _ in files.recevoir("notifications", attente=0, nombre=10)]


def lancer(client, texte, qui=INES):
    r = client.post("/api/missions", json={"texte": texte}, headers=qui)
    assert r.status_code == 200, r.text
    faire_travailler_le_worker()
    return client.get("/api/etat", headers=qui).json()


def test_mission_complete_trois_decisions(client):
    etat = lancer(client, "Mission inconnue -> plan de secours")
    decisions = [l["decision"] for l in etat["journal"]]
    assert decisions[0] == "mission" and decisions[-1] == "fin"
    assert {"autorise", "pause", "bloque"} <= set(decisions)
    assert etat["compteurs"]["en_attente"] == 1
    assert etat["statut"] == "pret"


def test_action_en_attente_envoie_une_notification(client):
    lancer(client, "Commande 1000 cartons de huile 5L chez Sarl Mediterranee pour profiter de la promotion")
    [n] = notifications()
    assert n["destinataire"] == "manager@exemple.com"
    assert n["montant"] == 5_000_000
    assert n["lien"].startswith("https://exemple.cloudfront.net/telephone.html?jeton=")


def test_validation_par_qr_code(client):
    lancer(client, "Commande 1000 cartons de huile 5L chez Sarl Mediterranee pour profiter de la promotion")
    jeton = notifications()[0]["jeton"]
    assert client.get(f"/api/demande?jeton={jeton}").json()["statut"] == "en_attente"

    assert client.post("/api/decision", json={"jeton": jeton, "choix": "approve"}).status_code == 200
    assert client.get(f"/api/demande?jeton={jeton}").json()["choix"] == "approve"
    # usage unique : une deuxième décision est refusée
    assert client.post("/api/decision", json={"jeton": jeton, "choix": "reject"}).status_code == 404

    catalogue = client.get("/api/catalogue", headers=INES).json()
    huile = next(p for p in catalogue["produits"] if p["nom"] == "huile 5L")
    assert huile["stock"] == 1040
    historique = client.get("/api/historique", headers=INES).json()
    assert historique[0]["statut"] == "valide"


def test_les_magasins_sont_isoles(client):
    lancer(client, "Commande 1000 cartons de huile 5L chez Sarl Mediterranee pour profiter de la promotion")
    etat_nouha = client.get("/api/etat", headers=NOUHA).json()
    assert etat_nouha["journal"] == [] and etat_nouha["magasin"] == "Magasin El Khroub"


def test_regles_du_magasin(client):
    r = client.put("/api/regles", json={"seuil_da": 100000, "variation_max": 0.3, "expiration_heures": 24},
                   headers=INES)
    assert r.status_code == 200
    etat = lancer(client, "Commande 100 sacs de farine 25kg chez Ets Constantine Distribution")
    assert etat["journal"][-2]["decision"] == "pause"  # 180 000 DA > nouveau seuil de 100 000 DA


def test_expiration(client):
    lancer(client, "Commande 1000 cartons de huile 5L chez Sarl Mediterranee pour profiter de la promotion")
    with db.transaction() as cur:
        cur.execute("UPDATE demandes SET cree_le = now() - interval '25 hours'")
    assert client.post("/api/interne/expirer").status_code == 403  # sans jeton interne
    assert client.post("/api/interne/expirer", headers=INTERNE).json() == {"expirees": 1}
    assert client.get("/api/etat", headers=INES).json()["compteurs"]["en_attente"] == 0


def test_import_catalogue(client):
    csv = "produit;stock;seuil_min;prix_vente;fournisseur;prix_achat\n" \
          "lait 1L;20;100;120;Laiterie Numidia;95\nriz 5kg;x;10;900;Sud Agro;700\n"
    r = client.post("/api/interne/catalogue", json={"magasin_id": 2, "csv": csv, "fichier": "test.csv"},
                    headers=INTERNE)
    assert r.json()["lignes_importees"] == 1 and len(r.json()["erreurs"]) == 1
    noms = [p["nom"] for p in client.get("/api/catalogue", headers=NOUHA).json()["produits"]]
    assert "lait 1L" in noms
    noms_ines = [p["nom"] for p in client.get("/api/catalogue", headers=INES).json()["produits"]]
    assert "lait 1L" not in noms_ines


def test_rapport(client):
    lancer(client, "Mission inconnue -> plan de secours")
    rapport = client.get("/api/interne/rapport", headers=INTERNE).json()
    assert rapport[0]["compteurs"]["bloque"] >= 1 and rapport[0]["lignes"]


def test_utilisateur_inconnu_refuse(client):
    assert client.get("/api/etat", headers={"X-Dev-Email": "pirate@exemple.com"}).status_code == 403


def test_message_sqs_en_double_ignore(client):
    client.post("/api/missions", json={"texte": "Augmente le prix du sucre 1kg à 200 DA"}, headers=INES)
    [(corps, _)] = files.recevoir("missions", attente=0)
    worker.traiter_en_securite(corps["mission_id"])
    worker.traiter_en_securite(corps["mission_id"])  # SQS peut livrer deux fois
    with db.transaction() as cur:
        cur.execute("SELECT count(*) AS n FROM journal WHERE decision = 'mission'")
        assert cur.fetchone()["n"] == 1


def test_secret_cloudfront(client, monkeypatch):
    import api

    monkeypatch.setattr(api, "ORIGIN_SECRET", "s3cret")
    assert client.get("/api/etat", headers=INES).status_code == 403
    assert client.get("/api/etat", headers={**INES, "X-Origin-Secret": "s3cret"}).status_code == 200
    assert client.get("/api/sante").status_code == 200


# --- Version 7 : sondes Kubernetes, métriques Prometheus, audit DynamoDB --------------

def test_sondes_kubernetes(client):
    assert client.get("/api/vivant").json() == {"ok": True}   # liveness : sans la base
    assert client.get("/api/sante").json() == {"ok": True}    # readiness : avec la base


def test_metriques_prometheus(client):
    lancer(client, "Mission inconnue -> plan de secours")
    r = client.get("/api/metrics")
    assert r.status_code == 200 and r.headers["content-type"].startswith("text/plain")
    texte = r.text
    assert 'gardien_decisions_total{decision="bloque"}' in texte
    assert 'gardien_missions_total{resultat="terminee"}' in texte
    assert any(l.startswith("gardien_http_requetes_total{") and 'route="/api/missions"' in l
               and 'methode="POST"' in l for l in texte.splitlines())
    assert "jeton" not in texte  # aucune donnée secrète dans les métriques


def test_audit_dans_dynamodb(client):
    lancer(client, "Commande 1000 cartons de huile 5L chez Sarl Mediterranee pour profiter de la promotion")
    jeton = notifications()[0]["jeton"]
    client.post("/api/decision", json={"jeton": jeton, "choix": "approve"})

    r = client.get("/api/audit", headers=INES).json()
    assert r["actif"] is True
    types = [l["type"] for l in r["lignes"]]
    assert types[0] == "decision_manager"                       # le plus récent en premier
    assert "decision_gardien" in types
    manager = r["lignes"][0]
    assert manager["choix"] == "approve" and manager["montant"] == 5_000_000
    assert all(jeton not in str(l) for l in r["lignes"])        # le jeton secret n'est jamais archivé
    assert client.get("/api/audit", headers=NOUHA).json()["lignes"] == []  # magasins isolés


def test_audit_en_panne_ne_bloque_pas(client, monkeypatch):
    def panne():
        raise RuntimeError("DynamoDB en panne")

    monkeypatch.setattr(audit, "table", panne)
    etat = lancer(client, "Commande 100 sacs de farine 25kg chez Ets Constantine Distribution")
    assert etat["journal"][-1]["decision"] == "fin"

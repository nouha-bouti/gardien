"""Journal d'audit dans Amazon DynamoDB.

Chaque décision importante y est écrite une fois, sans jamais être modifiée :
  - decision_gardien   le gardien a jugé une action de l'agent (autorisée, en pause, bloquée)
  - decision_manager   un humain a accepté ou refusé une action en attente (QR code)
  - expiration         une action en attente a été refusée faute de réponse

Pourquoi DynamoDB en plus de PostgreSQL ?
  PostgreSQL garde les données que l'application modifie (stock, règles, journal affiché).
  DynamoDB garde une trace qu'on ne fait qu'ajouter et relire par magasin, du plus récent
  au plus ancien : c'est exactement une requête Query sur une clé de partition.

Table (créée par Terraform, ou par le script LocalStack en local) :
  clé de partition  magasin     (texte)   ex. "1"
  clé de tri        horodatage  (texte)   ex. "2026-11-26T10:02:31.123456Z#a1b2c3d4"
  expire_le         (nombre)              suppression automatique après 90 jours (TTL)

Variables :
  DYNAMODB_TABLE     nom de la table ; vide = audit désactivé
  DYNAMODB_ENDPOINT  adresse de LocalStack en local ; vide sur AWS

Une panne de DynamoDB ne bloque JAMAIS Gardien : l'erreur est seulement affichée dans les logs.
"""

import config  # noqa: F401

import datetime
import os
import time
import uuid
from decimal import Decimal

TABLE = os.getenv("DYNAMODB_TABLE", "")
CONSERVATION_JOURS = int(os.getenv("AUDIT_CONSERVATION_JOURS", "90"))

_table = None


def actif():
    return bool(TABLE)


def table():
    global _table
    if _table is None:
        import boto3
        from botocore.config import Config

        # Délais courts : si DynamoDB ne répond pas, on abandonne vite plutôt que de ralentir une mission
        reglages = Config(connect_timeout=2, read_timeout=5, retries={"max_attempts": 2})
        _table = boto3.resource("dynamodb", endpoint_url=os.getenv("DYNAMODB_ENDPOINT") or None,
                                config=reglages).Table(TABLE)
    return _table


def _valeur(v):
    """DynamoDB n'accepte pas les nombres à virgule de Python (float) : on les convertit en Decimal."""
    if isinstance(v, float):
        return Decimal(str(round(v, 3)))
    if isinstance(v, (dict, list)):
        return str(v)[:500]
    return v


def enregistrer(magasin_id, type_evenement, **details):
    """Ajoute une ligne d'audit. Ne lève jamais d'exception."""
    if not actif():
        return None
    maintenant = datetime.datetime.now(datetime.timezone.utc)
    item = {
        "magasin": str(magasin_id),
        "horodatage": maintenant.strftime("%Y-%m-%dT%H:%M:%S.%fZ") + "#" + uuid.uuid4().hex[:8],
        "type": type_evenement,
        "expire_le": int(time.time()) + CONSERVATION_JOURS * 24 * 3600,
    }
    item.update({cle: _valeur(v) for cle, v in details.items() if v not in (None, "")})
    try:
        table().put_item(Item=item)
        return item
    except Exception as erreur:  # noqa: BLE001  l'audit ne doit jamais casser une mission
        print(f"[audit] DynamoDB injoignable : {str(erreur)[:150]}", flush=True)
        return None


def lister(magasin_id, limite=50):
    """Les dernières lignes d'audit d'un magasin, de la plus récente à la plus ancienne."""
    from boto3.dynamodb.conditions import Key

    reponse = table().query(KeyConditionExpression=Key("magasin").eq(str(magasin_id)),
                            ScanIndexForward=False, Limit=limite)
    lignes = []
    for item in reponse.get("Items", []):
        ligne = {cle: (int(v) if isinstance(v, Decimal) and v == v.to_integral_value() else
                       float(v) if isinstance(v, Decimal) else v)
                 for cle, v in item.items() if cle not in ("magasin", "expire_le")}
        ligne["horodatage"] = ligne["horodatage"].split("#")[0]
        lignes.append(ligne)
    return lignes

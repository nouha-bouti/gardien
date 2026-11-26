"""Files d'attente entre les services (Amazon SQS en production, ElasticMQ en local).

Deux files :
  missions       API -> worker de l'agent       (une mission à traiter)
  notifications  worker -> Lambda notifications (un email avec QR code à envoyer)

QUEUE_MODE=direct : pas de file du tout, tout tourne dans le même programme.
Pratique pour lancer Gardien sur un PC sans Docker ni AWS.
"""

import config  # noqa: F401

import json
import os

MODE = os.getenv("QUEUE_MODE", "sqs")  # sqs ou direct
URLS = {
    "missions": os.getenv("SQS_MISSIONS_URL", ""),
    "notifications": os.getenv("SQS_NOTIFICATIONS_URL", ""),
}
# En local, on peut donner seulement le nom de la file : l'adresse est demandée au service
NOMS = {"missions": os.getenv("SQS_MISSIONS_NOM", "gardien-missions"),
        "notifications": os.getenv("SQS_NOTIFICATIONS_NOM", "gardien-notifications")}

_client = None


def client():
    global _client
    if _client is None:
        import boto3

        # SQS_ENDPOINT = http://elasticmq:9324 en local ; vide sur AWS
        _client = boto3.client("sqs", endpoint_url=os.getenv("SQS_ENDPOINT") or None)
    return _client


def direct():
    return MODE == "direct"


def url(file):
    if not URLS[file]:
        URLS[file] = client().get_queue_url(QueueName=NOMS[file])["QueueUrl"]
    return URLS[file]


def envoyer(file, message):
    client().send_message(QueueUrl=url(file), MessageBody=json.dumps(message, ensure_ascii=False))


def recevoir(file, attente=20, nombre=1):
    """Attente longue (long polling) : pas de requête inutile, donc presque gratuit."""
    reponse = client().receive_message(QueueUrl=url(file), MaxNumberOfMessages=nombre,
                                       WaitTimeSeconds=attente)
    return [(json.loads(m["Body"]), m["ReceiptHandle"]) for m in reponse.get("Messages", [])]


def supprimer(file, recu):
    client().delete_message(QueueUrl=url(file), ReceiptHandle=recu)

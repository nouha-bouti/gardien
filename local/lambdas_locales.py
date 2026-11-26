"""Remplace AWS Lambda + EventBridge en local (docker-compose).

  - lit la file « notifications » (ElasticMQ) et appelle la Lambda notifications ;
  - appelle la Lambda expiration toutes les EXPIRATION_SECONDES secondes.

Rapport du soir à la demande :
  docker compose exec lambdas python local/lambdas_locales.py rapport
"""

import importlib.util
import os
import sys
import time
from pathlib import Path

RACINE = Path(__file__).parent.parent
sys.path.insert(0, str(RACINE / "lambdas" / "commun"))

import boto3  # noqa: E402


def charger(nom):
    spec = importlib.util.spec_from_file_location(f"lambda_{nom}", RACINE / "lambdas" / nom / "handler.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.handler


def boucle():
    sqs = boto3.client("sqs", endpoint_url=os.environ["SQS_ENDPOINT"])
    file = os.getenv("SQS_NOTIFICATIONS_URL") or sqs.get_queue_url(
        QueueName=os.getenv("SQS_NOTIFICATIONS_NOM", "gardien-notifications"))["QueueUrl"]
    notifications, expiration = charger("notifications"), charger("expiration")
    intervalle = int(os.getenv("EXPIRATION_SECONDES", "300"))
    prochaine_expiration = time.time() + 30
    print("[lambdas locales] Prêtes", flush=True)
    while True:
        try:
            messages = sqs.receive_message(QueueUrl=file, MaxNumberOfMessages=5, WaitTimeSeconds=10)
            messages = messages.get("Messages", [])
            if messages:
                event = {"Records": [{"messageId": m["MessageId"], "body": m["Body"]} for m in messages]}
                echecs = {e["itemIdentifier"] for e in notifications(event)["batchItemFailures"]}
                for m in messages:
                    if m["MessageId"] not in echecs:
                        sqs.delete_message(QueueUrl=file, ReceiptHandle=m["ReceiptHandle"])
            if time.time() >= prochaine_expiration:
                expiration()
                prochaine_expiration = time.time() + intervalle
        except Exception as erreur:  # noqa: BLE001
            print(f"[lambdas locales] {erreur}", flush=True)
            time.sleep(5)


if __name__ == "__main__":
    if sys.argv[1:] == ["rapport"]:
        print(charger("rapport")())
    else:
        boucle()

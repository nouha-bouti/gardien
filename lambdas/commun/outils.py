"""Outils partagés par les fonctions Lambda (copiés dans chaque paquet par build.py).

Les Lambda ne touchent PAS directement à la base de données : elles appellent les
routes /api/interne de l'API avec un jeton secret. Elles n'ont donc pas besoin
d'être dans le VPC, et on évite un NAT Gateway (environ 32 $ par mois).
"""

import json
import os
import smtplib
import urllib.error
import urllib.request
from functools import lru_cache

API_URL = os.getenv("API_URL", "http://localhost:8000/api").rstrip("/")
EMAIL_MODE = os.getenv("EMAIL_MODE", "ses")  # ses, smtp ou console


@lru_cache
def secrets():
    """Secrets lus dans AWS Secrets Manager (SECRET_ID), sinon dans les variables d'environnement."""
    secret_id = os.getenv("SECRET_ID")
    if not secret_id:
        return dict(os.environ)
    import boto3

    return json.loads(boto3.client("secretsmanager").get_secret_value(SecretId=secret_id)["SecretString"])


def secret(cle, defaut=""):
    return os.getenv(cle) or secrets().get(cle) or defaut


def appel_api(methode, chemin, corps=None, delai=20):
    """Appelle une route interne de l'API (à travers le Load Balancer sur AWS)."""
    donnees = None if corps is None else json.dumps(corps).encode()
    requete = urllib.request.Request(
        API_URL + chemin, data=donnees, method=methode,
        headers={"Content-Type": "application/json", "X-Interne-Token": secret("INTERNE_TOKEN"),
                 "User-Agent": "gardien-lambda"})
    try:
        with urllib.request.urlopen(requete, timeout=delai) as reponse:  # noqa: S310 (URL de config)
            return json.loads(reponse.read() or b"null")
    except urllib.error.HTTPError as erreur:
        raise RuntimeError(f"API {methode} {chemin} -> {erreur.code} : {erreur.read()[:200]!r}") from erreur


def expediteur():
    return secret("EMAIL_EXPEDITEUR")


def envoyer_email(message):
    """Envoie un email.message.EmailMessage (From et To déjà remplis)."""
    if EMAIL_MODE == "console":
        print(f"[email] (console) À {message['To']} : {message['Subject']}")
        return f"Email simulé pour {message['To']}"
    if EMAIL_MODE == "smtp":  # Gmail, si SES n'est pas disponible sur le compte
        with smtplib.SMTP(os.getenv("SMTP_HOST", "smtp.gmail.com"), int(os.getenv("SMTP_PORT", "587")),
                          timeout=20) as s:
            s.starttls()
            s.login(expediteur(), secret("EMAIL_MOT_DE_PASSE").replace(" ", ""))
            s.send_message(message)
        return f"Email envoyé à {message['To']}"

    import boto3

    boto3.client("ses").send_raw_email(Source=expediteur(), Destinations=[message["To"]],
                                       RawMessage={"Data": message.as_bytes()})
    return f"Email envoyé à {message['To']} (Amazon SES)"


def s3():
    import boto3

    return boto3.client("s3")

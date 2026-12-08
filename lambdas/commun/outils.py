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
EMAIL_MODE = os.getenv("EMAIL_MODE", "ses")  # ses, smtp, sns ou console
# Sujet SNS : AWS n'accepte que de l'ASCII (pas d'accents)
TOPIC_VALIDATIONS = os.getenv("TOPIC_VALIDATIONS", "")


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


def sujet_ascii(texte):
    import unicodedata

    texte = unicodedata.normalize("NFKD", texte).encode("ascii", "ignore").decode()
    return " ".join(texte.split())[:99] or "Gardien"


def envoyer_sns(message):
    """Email texte par Amazon SNS (topic « validations », le validateur a confirmé son abonnement).
    Pas d'image : le lien de validation est dans le texte (il s'ouvre d'un clic sur le téléphone)."""
    import boto3

    corps = message.get_body(preferencelist=("plain",)).get_content()
    boto3.client("sns").publish(TopicArn=TOPIC_VALIDATIONS, Subject=sujet_ascii(message["Subject"]), Message=corps)
    return f"Email envoyé à {message['To']} (Amazon SNS)"


def envoyer_smtp(message):
    hote, port = os.getenv("SMTP_HOST", "smtp.gmail.com"), int(os.getenv("SMTP_PORT", "587"))
    mot_de_passe = secret("EMAIL_MOT_DE_PASSE").replace(" ", "")
    try:
        with smtplib.SMTP(hote, port, timeout=15) as s:
            s.starttls()
            s.login(expediteur(), mot_de_passe)
            s.send_message(message)
    except (smtplib.SMTPServerDisconnected, OSError) as erreur:
        if isinstance(erreur, smtplib.SMTPAuthenticationError):
            raise
        print(f"[email] port {port} injoignable ({erreur}) : essai en SSL sur le port 465")
        with smtplib.SMTP_SSL(hote, 465, timeout=15) as s:
            s.login(expediteur(), mot_de_passe)
            s.send_message(message)
    return f"Email envoyé à {message['To']}"


def envoyer_email(message):
    """Envoie un email.message.EmailMessage (From et To déjà remplis)."""
    if EMAIL_MODE == "console":
        print(f"[email] (console) À {message['To']} : {message['Subject']}")
        return f"Email simulé pour {message['To']}"
    if EMAIL_MODE == "sns":
        return envoyer_sns(message)
    if EMAIL_MODE == "smtp":  # Gmail, si SES n'est pas disponible sur le compte
        try:
            return envoyer_smtp(message)
        except Exception as erreur:  # noqa: BLE001  (mot de passe refusé, ou connexion coupée)
            # Learner Lab : la connexion vers Gmail peut être coupée par le réseau d'AWS
            if not TOPIC_VALIDATIONS:
                raise
            print(f"[email] Gmail injoignable ({erreur}) : envoi par Amazon SNS")
            return envoyer_sns(message)

    import boto3

    boto3.client("ses").send_raw_email(Source=expediteur(), Destinations=[message["To"]],
                                       RawMessage={"Data": message.as_bytes()})
    return f"Email envoyé à {message['To']} (Amazon SES)"


def s3():
    import boto3

    return boto3.client("s3")

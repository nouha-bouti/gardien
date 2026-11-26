"""Chargement de la configuration, à importer EN PREMIER dans chaque programme.

Ordre de priorité (la première valeur trouvée gagne) :
  1. variable déjà définie dans l'environnement (terminal, docker-compose, EC2)
  2. fichier .env (en local uniquement, jamais sur GitHub)
  3. AWS Secrets Manager, si SECRET_ID est défini (en production sur AWS)

Sur AWS, aucun secret n'est écrit sur le disque du serveur : l'instance lit le
secret au démarrage grâce à son rôle IAM.
"""

import json
import os
from pathlib import Path

ICI = Path(__file__).parent


def _charger_fichier_env():
    for nom in (".env", ".env.txt"):
        for dossier in (ICI, ICI.parent):
            fichier = dossier / nom
            if not fichier.exists():
                continue
            for ligne in fichier.read_text(encoding="utf-8-sig").splitlines():
                ligne = ligne.strip()
                if not ligne or ligne.startswith("#") or "=" not in ligne:
                    continue
                cle, valeur = ligne.split("=", 1)
                os.environ.setdefault(cle.strip(), valeur.strip().strip('"').strip("'"))
            return


def _charger_secrets_manager():
    secret_id = os.getenv("SECRET_ID")
    if not secret_id:
        return
    import boto3  # seulement sur AWS

    valeur = boto3.client("secretsmanager").get_secret_value(SecretId=secret_id)["SecretString"]
    for cle, v in json.loads(valeur).items():
        if v not in (None, ""):
            os.environ.setdefault(cle, str(v))
    print(f"[config] Secrets chargés depuis Secrets Manager ({secret_id})")


_charger_fichier_env()
_charger_secrets_manager()


def get(cle, defaut=""):
    return os.getenv(cle, defaut)


def database_url():
    """URL PostgreSQL : DATABASE_URL directe, ou reconstruite à partir des morceaux (RDS)."""
    if os.getenv("DATABASE_URL"):
        return os.environ["DATABASE_URL"]
    return "host={h} port={p} dbname={d} user={u} password={pw} sslmode={s}".format(
        h=get("DB_HOST", "localhost"), p=get("DB_PORT", "5432"), d=get("DB_NAME", "gardien"),
        u=get("DB_USER", "gardien"), pw=get("DB_PASSWORD", "gardien"),
        s=get("DB_SSLMODE", "prefer"))

"""Qui est connecté, et à quel magasin a-t-il accès ?

AUTH_MODE=cognito (AWS) : le navigateur envoie le jeton d'identité Amazon Cognito dans
                          l'en-tête X-Id-Token ; on vérifie sa signature, son émetteur,
                          son client et sa date d'expiration.
AUTH_MODE=dev (local)   : pas de mot de passe, l'email est choisi dans une liste
                          (en-tête X-Dev-Email). À ne jamais utiliser en production.
"""

import config  # noqa: F401

import os
import secrets
from functools import lru_cache

from fastapi import Header, HTTPException

import db

MODE = os.getenv("AUTH_MODE", "dev")
REGION = os.getenv("AWS_REGION") or os.getenv("AWS_DEFAULT_REGION") or "us-east-1"  # seule région du Learner Lab
POOL_ID = os.getenv("COGNITO_USER_POOL_ID", "")
CLIENT_ID = os.getenv("COGNITO_CLIENT_ID", "")


@lru_cache
def _jwks():
    import jwt

    return jwt.PyJWKClient(f"https://cognito-idp.{REGION}.amazonaws.com/{POOL_ID}/.well-known/jwks.json")


def email_depuis_cognito(jeton):
    import jwt

    try:
        cle = _jwks().get_signing_key_from_jwt(jeton).key
        claims = jwt.decode(jeton, cle, algorithms=["RS256"], audience=CLIENT_ID,
                            issuer=f"https://cognito-idp.{REGION}.amazonaws.com/{POOL_ID}")
    except Exception as erreur:  # noqa: BLE001
        raise HTTPException(401, f"Session invalide ou expirée ({type(erreur).__name__})") from erreur
    if claims.get("token_use") != "id" or not claims.get("email"):
        raise HTTPException(401, "Jeton d'identité attendu")
    return claims["email"].lower()


def utilisateur(x_id_token: str = Header(default=""), x_dev_email: str = Header(default="")):
    """Dépendance FastAPI : renvoie {email, magasin_id, magasin} ou une erreur 401 / 403."""
    if MODE == "cognito":
        if not x_id_token:
            raise HTTPException(401, "Connexion requise")
        email = email_depuis_cognito(x_id_token)
    else:
        email = x_dev_email.strip().lower()

    with db.transaction() as cur:
        if email:
            cur.execute("""SELECT u.email, u.magasin_id, m.nom AS magasin FROM utilisateurs u
                           JOIN magasins m ON m.id = u.magasin_id WHERE u.email = %s""", (email,))
        else:  # mode dev sans choix : premier utilisateur
            cur.execute("""SELECT u.email, u.magasin_id, m.nom AS magasin FROM utilisateurs u
                           JOIN magasins m ON m.id = u.magasin_id ORDER BY u.magasin_id, u.email LIMIT 1""")
        u = cur.fetchone()
    if u is None:
        raise HTTPException(403, f"{email or 'Utilisateur'} n'est rattaché à aucun magasin")
    return u


def service_interne(x_interne_token: str = Header(default="")):
    """Appels des Lambda (expiration, rapport, import, statut d'email) : jeton partagé."""
    attendu = os.getenv("INTERNE_TOKEN", "")
    if not attendu or not secrets.compare_digest(x_interne_token, attendu):
        raise HTTPException(403, "Réservé aux services internes")

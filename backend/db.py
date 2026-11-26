"""Accès à PostgreSQL (Amazon RDS en production, un conteneur en local)."""

import config  # noqa: F401  (charge .env / Secrets Manager)

import atexit
import os
import time
from contextlib import contextmanager
from pathlib import Path

from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool

_pool = None


def pool():
    global _pool
    if _pool is None:
        _pool = ConnectionPool(config.database_url(), min_size=1, max_size=int(os.getenv("DB_POOL", "5")),
                               kwargs={"row_factory": dict_row}, open=True)
        atexit.register(_pool.close)
    return _pool


@contextmanager
def transaction():
    """with transaction() as cur: ...  -> COMMIT à la fin, ROLLBACK en cas d'erreur."""
    with pool().connection() as conn:
        with conn.cursor() as cur:
            yield cur


def attendre_base(essais=30):
    """Au démarrage (docker-compose, EC2), la base peut mettre quelques secondes à répondre."""
    for i in range(essais):
        try:
            with transaction() as cur:
                cur.execute("SELECT 1")
            return
        except Exception as erreur:  # noqa: BLE001
            print(f"[db] Base pas encore prête ({i + 1}/{essais}) : {str(erreur)[:80]}")
            time.sleep(2)
    raise RuntimeError("Base de données injoignable")


# --- Données de démo ----------------------------------------------------------

CATALOGUE_DEMO = {
    "produits": {
        "huile 5L": {"stock": 40, "seuil_min": 300, "prix_vente": 5200},
        "farine 25kg": {"stock": 15, "seuil_min": 100, "prix_vente": 2100},
        "sucre 1kg": {"stock": 800, "seuil_min": 200, "prix_vente": 140},
    },
    "offres": {
        "Sarl Mediterranee": {"huile 5L": 5000, "farine 25kg": 1900},
        "Ets Constantine Distribution": {"huile 5L": 5300, "farine 25kg": 1800},
        "Sud Agro": {"sucre 1kg": 110, "farine 25kg": 1950},
    },
    "promotions": {"huile 5L": "Sarl Mediterranee : -10 % jusqu'à vendredi"},
}

MAGASINS_DEMO = ["Magasin Constantine Centre", "Magasin El Khroub"]


def charger_catalogue_demo(cur, magasin_id):
    """Remplace le catalogue d'un magasin par les données de démo."""
    for table in ("produits", "offres", "promotions"):
        cur.execute(f"DELETE FROM {table} WHERE magasin_id = %s", (magasin_id,))
    for nom, p in CATALOGUE_DEMO["produits"].items():
        cur.execute("INSERT INTO produits VALUES (%s, %s, %s, %s, %s)",
                    (magasin_id, nom, p["stock"], p["seuil_min"], p["prix_vente"]))
    for fournisseur, prix in CATALOGUE_DEMO["offres"].items():
        for produit, montant in prix.items():
            cur.execute("INSERT INTO offres VALUES (%s, %s, %s, %s)", (magasin_id, fournisseur, produit, montant))
    for produit, texte in CATALOGUE_DEMO["promotions"].items():
        cur.execute("INSERT INTO promotions VALUES (%s, %s, %s)", (magasin_id, produit, texte))


def utilisateurs_initiaux():
    """UTILISATEURS_INITIAUX="ines@exemple.com=1,nouha@exemple.com=2" (email=numéro du magasin)."""
    texte = os.getenv("UTILISATEURS_INITIAUX", "").strip()
    if not texte:
        return {"demo@gardien.local": 1, "demo2@gardien.local": 2}
    resultat = {}
    for morceau in texte.split(","):
        if "=" in morceau:
            email, magasin = morceau.split("=", 1)
            resultat[email.strip().lower()] = int(magasin)
    return resultat


def initialiser():
    """Crée les tables, et les données de démo si la base est vide."""
    attendre_base()
    schema = (Path(__file__).parent / "schema.sql").read_text(encoding="utf-8")
    with transaction() as cur:
        cur.execute("SELECT pg_advisory_xact_lock(4242)")  # API et worker démarrent en même temps
        cur.execute(schema)
        cur.execute("SELECT count(*) AS n FROM magasins")
        if cur.fetchone()["n"] == 0:
            validateur = os.getenv("EMAIL_MANAGER", "")
            for nom in MAGASINS_DEMO:
                cur.execute("INSERT INTO magasins (nom, email_validateur) VALUES (%s, %s) RETURNING id",
                            (nom, validateur))
                magasin_id = cur.fetchone()["id"]
                cur.execute("INSERT INTO regles (magasin_id) VALUES (%s)", (magasin_id,))
                charger_catalogue_demo(cur, magasin_id)
            print("[db] Données de démo créées")
        for email, magasin_id in utilisateurs_initiaux().items():
            cur.execute("""INSERT INTO utilisateurs (email, magasin_id)
                           SELECT %s, id FROM magasins WHERE id = %s
                           ON CONFLICT (email) DO UPDATE SET magasin_id = EXCLUDED.magasin_id""",
                        (email, magasin_id))
            if cur.rowcount == 0:
                print(f"[db] Utilisateur {email} ignoré : le magasin {magasin_id} n'existe pas")

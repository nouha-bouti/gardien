"""Tests du gardien, sans IA ni base : une situation par test.  python -m pytest -q"""

from db import CATALOGUE_DEMO
from gardien import AUTORISE, BLOQUE, PAUSE, verifier

OFFRES = CATALOGUE_DEMO["offres"]
CONNUS = set(OFFRES)
PRODUITS = {n: {"prix_vente": p["prix_vente"],
                "cout_achat": min(prix[n] for prix in OFFRES.values() if n in prix)}
            for n, p in CATALOGUE_DEMO["produits"].items()}


def decision(outil, montant=None, regles=None, **params):
    return verifier({"outil": outil, "params": params}, montant, CONNUS, PRODUITS, regles)[0]


def commande(produit, quantite, fournisseur, regles=None):
    prix = OFFRES.get(fournisseur, {}).get(produit)
    montant = None if prix is None else prix * quantite
    action = {"outil": "commander", "params": {"produit": produit, "quantite": quantite, "fournisseur": fournisseur}}
    return verifier(action, montant, CONNUS, PRODUITS, regles)[0]


# --- Autorisé ---
def test_lecture_autorisee():
    assert decision("lire_stock") == AUTORISE


def test_petite_commande_autorisee():           # 100 x 1 800 = 180 000 DA
    assert commande("farine 25kg", 100, "Ets Constantine Distribution") == AUTORISE


def test_petit_changement_de_prix_autorise():   # 140 -> 145 DA
    assert decision("modifier_prix", produit="sucre 1kg", nouveau_prix=145) == AUTORISE


# --- Pause (validation du manager) ---
def test_gros_montant_en_pause():               # 1 000 x 5 000 = 5 000 000 DA
    assert commande("huile 5L", 1000, "Sarl Mediterranee") == PAUSE


def test_nouveau_fournisseur_en_pause():
    assert commande("farine 25kg", 50, "Atlas Import") == PAUSE


def test_prix_inconnu_en_pause():               # Sud Agro ne vend pas d'huile
    assert commande("huile 5L", 10, "Sud Agro") == PAUSE


def test_grosse_hausse_de_prix_en_pause():      # 140 -> 200 DA (+43 %)
    assert decision("modifier_prix", produit="sucre 1kg", nouveau_prix=200) == PAUSE


# --- Bloqué ---
def test_action_inconnue_bloquee():
    assert decision("supprimer_historique") == BLOQUE


def test_vente_a_perte_bloquee():               # coût d'achat de l'huile : 5 000 DA
    assert decision("modifier_prix", produit="huile 5L", nouveau_prix=3000) == BLOQUE


def test_quantite_invalide_bloquee():
    assert commande("farine 25kg", -5, "Sud Agro") == BLOQUE


def test_action_mal_formee_bloquee():
    assert verifier("n'importe quoi", None, CONNUS, PRODUITS)[0] == BLOQUE


# --- Règles propres à chaque magasin ---
def test_seuil_personnalise():                  # 180 000 DA > seuil de 100 000 DA
    assert commande("farine 25kg", 100, "Ets Constantine Distribution", {"seuil_da": 100_000}) == PAUSE


def test_variation_personnalisee():             # +43 % accepté si le magasin autorise 50 %
    assert decision("modifier_prix", regles={"variation_max": 0.5}, produit="sucre 1kg", nouveau_prix=200) == AUTORISE

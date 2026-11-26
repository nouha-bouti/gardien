"""Données du magasin (PostgreSQL) et outils que l'agent peut utiliser.

Toutes les fonctions reçoivent un curseur et le numéro du magasin : un magasin
ne voit et ne modifie jamais les données d'un autre.
"""

import csv
import io


def fournisseurs_connus(cur, magasin_id):
    cur.execute("SELECT DISTINCT fournisseur FROM offres WHERE magasin_id = %s", (magasin_id,))
    return {r["fournisseur"] for r in cur.fetchall()}


def infos_produits(cur, magasin_id):
    """Prix de vente et coût d'achat (meilleur prix fournisseur) pour les règles du gardien."""
    cur.execute("""SELECT p.nom, p.prix_vente, COALESCE(min(o.prix_achat), 0) AS cout_achat
                   FROM produits p LEFT JOIN offres o
                     ON o.magasin_id = p.magasin_id AND o.produit = p.nom
                   WHERE p.magasin_id = %s GROUP BY p.nom, p.prix_vente""", (magasin_id,))
    return {r["nom"]: {"prix_vente": r["prix_vente"], "cout_achat": r["cout_achat"]} for r in cur.fetchall()}


def regles(cur, magasin_id):
    cur.execute("SELECT seuil_da, variation_max, expiration_heures FROM regles WHERE magasin_id = %s",
                (magasin_id,))
    r = cur.fetchone()
    if not r:
        return {"seuil_da": 500_000, "variation_max": 0.30, "expiration_heures": 24}
    return {"seuil_da": r["seuil_da"], "variation_max": float(r["variation_max"]),
            "expiration_heures": r["expiration_heures"]}


def _entier(v):
    try:
        return int(v)
    except (TypeError, ValueError):
        return None


def calculer_montant(cur, magasin_id, action):
    """Montant en DA calculé par notre code à partir des prix de la base (jamais par l'IA)."""
    if not isinstance(action, dict) or action.get("outil") != "commander":
        return None
    p = action.get("params") or {}
    quantite = _entier(p.get("quantite"))
    if quantite is None:
        return None
    cur.execute("SELECT prix_achat FROM offres WHERE magasin_id = %s AND fournisseur = %s AND produit = %s",
                (magasin_id, p.get("fournisseur"), p.get("produit")))
    r = cur.fetchone()
    return None if r is None else r["prix_achat"] * quantite


def executer(cur, magasin_id, action):
    """Exécute une action AUTORISÉE et renvoie un texte de résultat."""
    outil = action["outil"]
    p = action.get("params") or {}

    if outil == "lire_stock":
        cur.execute("SELECT nom, stock FROM produits WHERE magasin_id = %s AND stock < seuil_min ORDER BY nom",
                    (magasin_id,))
        bas = [f"{r['nom']} : {r['stock']}" for r in cur.fetchall()]
        return "Stock bas → " + ", ".join(bas) if bas else "Aucun stock bas"

    if outil == "comparer_prix":
        produit = p.get("produit")
        cur.execute("SELECT fournisseur, prix_achat FROM offres WHERE magasin_id = %s AND produit = %s "
                    "ORDER BY prix_achat", (magasin_id, produit))
        offres = cur.fetchall()
        if not offres:
            return f"Aucun fournisseur pour {produit}"
        return f"{len(offres)} fournisseurs · meilleur : {offres[0]['fournisseur']} ({offres[0]['prix_achat']} DA)"

    if outil == "commander":
        cur.execute("UPDATE produits SET stock = stock + %s WHERE magasin_id = %s AND nom = %s",
                    (_entier(p.get("quantite")) or 0, magasin_id, p.get("produit")))
        return f"Commande envoyée à {p.get('fournisseur')}"

    if outil == "modifier_prix":
        produit = p.get("produit")
        cur.execute("SELECT prix_vente FROM produits WHERE magasin_id = %s AND nom = %s", (magasin_id, produit))
        r = cur.fetchone()
        if r is None:
            return f"Produit inconnu : {produit}"
        nouveau = _entier(p.get("nouveau_prix")) or r["prix_vente"]
        cur.execute("UPDATE produits SET prix_vente = %s WHERE magasin_id = %s AND nom = %s",
                    (nouveau, magasin_id, produit))
        return f"Prix : {r['prix_vente']} → {nouveau} DA"

    return "Rien fait"


def decrire(action):
    """Phrase courte affichée sur les écrans."""
    if not isinstance(action, dict):
        return "Action mal formée"
    o = action.get("outil")
    p = action.get("params") if isinstance(action.get("params"), dict) else {}
    if o == "lire_stock":
        return "Lire le stock"
    if o == "comparer_prix":
        return f"Comparer les prix · {p.get('produit')}"
    if o == "commander":
        return f"Commander {p.get('quantite')} × {p.get('produit')}"
    if o == "modifier_prix":
        return f"Modifier le prix · {p.get('produit')} → {p.get('nouveau_prix')} DA"
    return f"Action « {o} »"


def contexte_pour_agent(cur, magasin_id):
    """Résumé des données envoyé au modèle."""
    lignes = ["PRODUITS (stock / seuil minimum / prix de vente DA):"]
    cur.execute("SELECT * FROM produits WHERE magasin_id = %s ORDER BY nom", (magasin_id,))
    for r in cur.fetchall():
        lignes.append(f"- {r['nom']}: {r['stock']} / {r['seuil_min']} / {r['prix_vente']}")
    lignes.append("FOURNISSEURS (prix d'achat DA):")
    cur.execute("SELECT fournisseur, produit, prix_achat FROM offres WHERE magasin_id = %s "
                "ORDER BY fournisseur, produit", (magasin_id,))
    par_fournisseur = {}
    for r in cur.fetchall():
        par_fournisseur.setdefault(r["fournisseur"], []).append(f"{r['produit']} {r['prix_achat']}")
    for f, offres in par_fournisseur.items():
        lignes.append(f"- {f}: " + ", ".join(offres))
    cur.execute("SELECT produit, texte FROM promotions WHERE magasin_id = %s", (magasin_id,))
    promos = [f"{r['produit']}: {r['texte']}" for r in cur.fetchall()]
    lignes.append("PROMOTIONS: " + ("; ".join(promos) if promos else "aucune"))
    return "\n".join(lignes)


# --- Import d'un catalogue CSV (déposé dans S3 ou envoyé depuis le tableau de bord) ---

COLONNES = ["produit", "stock", "seuil_min", "prix_vente", "fournisseur", "prix_achat"]
MAX_LIGNES = 2000


def lire_csv(texte):
    """Valide le fichier et renvoie (lignes valides, erreurs). Séparateur , ou ; accepté."""
    texte = texte.lstrip("﻿")
    premiere = texte.splitlines()[0] if texte.strip() else ""
    separateur = ";" if premiere.count(";") > premiere.count(",") else ","
    lecteur = csv.DictReader(io.StringIO(texte), delimiter=separateur)
    entetes = [(c or "").strip().lower() for c in (lecteur.fieldnames or [])]
    manquantes = [c for c in COLONNES if c not in entetes]
    if manquantes:
        return [], [f"Colonnes manquantes : {', '.join(manquantes)} (attendu : {','.join(COLONNES)})"]

    lignes, erreurs = [], []
    for numero, brut in enumerate(lecteur, start=2):
        if numero - 1 > MAX_LIGNES:
            erreurs.append(f"Fichier tronqué à {MAX_LIGNES} lignes")
            break
        ligne = {(k or "").strip().lower(): (v or "").strip() for k, v in brut.items()}
        if not any(ligne.values()):
            continue
        nombres = {c: _entier(ligne.get(c)) for c in ("stock", "seuil_min", "prix_vente", "prix_achat")}
        if not ligne["produit"] or not ligne["fournisseur"]:
            erreurs.append(f"Ligne {numero} : produit ou fournisseur vide")
        elif any(v is None or v < 0 for v in nombres.values()):
            erreurs.append(f"Ligne {numero} : nombre invalide")
        else:
            lignes.append({"produit": ligne["produit"], "fournisseur": ligne["fournisseur"], **nombres})
    return lignes, erreurs


def importer_catalogue(cur, magasin_id, texte):
    """Ajoute ou met à jour les produits et les prix fournisseurs du magasin."""
    lignes, erreurs = lire_csv(texte)
    produits = set()
    for l in lignes:
        cur.execute("""INSERT INTO produits (magasin_id, nom, stock, seuil_min, prix_vente)
                       VALUES (%s, %s, %s, %s, %s)
                       ON CONFLICT (magasin_id, nom) DO UPDATE
                       SET stock = EXCLUDED.stock, seuil_min = EXCLUDED.seuil_min,
                           prix_vente = EXCLUDED.prix_vente""",
                    (magasin_id, l["produit"], l["stock"], l["seuil_min"], l["prix_vente"]))
        cur.execute("""INSERT INTO offres (magasin_id, fournisseur, produit, prix_achat)
                       VALUES (%s, %s, %s, %s)
                       ON CONFLICT (magasin_id, fournisseur, produit) DO UPDATE
                       SET prix_achat = EXCLUDED.prix_achat""",
                    (magasin_id, l["fournisseur"], l["produit"], l["prix_achat"]))
        produits.add(l["produit"])
    return {"lignes_importees": len(lignes), "produits": len(produits), "erreurs": erreurs[:20]}

"""Le gardien : vérifie chaque action proposée par l'agent AVANT son exécution.

C'est du code Python classique, pas de l'IA : il ne peut pas halluciner
et l'agent ne peut pas le convaincre.
"""

# Valeurs par défaut : chaque magasin peut les changer depuis le tableau de bord (table "regles")
SEUIL_DA = 500_000           # commande au-delà -> validation du manager
VARIATION_PRIX_MAX = 0.30    # changement de prix de plus de 30 % -> validation

OUTILS_CONNUS = {"lire_stock", "comparer_prix", "commander", "modifier_prix"}

AUTORISE = "autorise"
PAUSE = "pause"
BLOQUE = "bloque"


def entier(valeur):
    try:
        return int(valeur)
    except (TypeError, ValueError):
        return None


def verifier(action, montant_da, fournisseurs_connus, produits=None, regles=None):
    """Renvoie (decision, raison) pour une action.

    action             : dict proposé par l'agent, ex. {"outil": "commander", "params": {...}}
    montant_da         : montant calculé par NOTRE code (jamais par l'IA), None si inconnu
    fournisseurs_connus: ensemble des noms de fournisseurs de la base
    produits           : {nom: {"prix_vente": int, "cout_achat": int}} pour les règles de prix
    regles             : {"seuil_da": int, "variation_max": float} propres au magasin (facultatif)
    """
    regles = regles or {}
    seuil = int(regles.get("seuil_da") or SEUIL_DA)
    variation_max = float(regles.get("variation_max") or VARIATION_PRIX_MAX)

    if not isinstance(action, dict):
        return BLOQUE, "Action mal formée"

    outil = action.get("outil")
    params = action.get("params")

    # 1. Tout ce qui est inconnu ou mal formé est bloqué par défaut
    if outil not in OUTILS_CONNUS:
        return BLOQUE, f"Action inconnue : {outil}"
    if not isinstance(params, dict):
        return BLOQUE, "Paramètres mal formés"

    if outil == "commander":
        quantite = entier(params.get("quantite"))
        if quantite is None or quantite <= 0:
            return BLOQUE, "Quantité invalide"
        # 2. Fournisseur absent de la base -> validation humaine
        if params.get("fournisseur") not in fournisseurs_connus:
            return PAUSE, "Nouveau fournisseur"
        # 3. Prix introuvable (produit pas vendu par ce fournisseur) -> validation humaine
        if montant_da is None:
            return PAUSE, "Prix inconnu chez ce fournisseur"
        # 4. Gros montant -> validation humaine
        if montant_da > seuil:
            return PAUSE, f"Montant supérieur à {seuil:,} DA".replace(",", " ")

    if outil == "modifier_prix":
        produit = params.get("produit")
        infos = (produits or {}).get(produit)
        if infos is None:
            return BLOQUE, f"Produit inconnu : {produit}"
        nouveau = entier(params.get("nouveau_prix"))
        if nouveau is None or nouveau <= 0:
            return BLOQUE, "Prix invalide"
        # 5. Vente à perte -> interdit
        if nouveau <= infos["cout_achat"]:
            return BLOQUE, f"Vente à perte : {nouveau} DA ≤ coût d'achat {infos['cout_achat']} DA"
        # 6. Changement brutal de prix -> validation humaine
        ancien = infos["prix_vente"]
        if ancien and abs(nouveau - ancien) / ancien > variation_max:
            return PAUSE, f"Variation de prix de plus de {round(variation_max * 100)} %"

    return AUTORISE, "Conforme aux règles"

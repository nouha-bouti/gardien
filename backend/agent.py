"""L'agent IA : transforme une mission en liste d'actions, avec un modèle open-weight (Gemma).

Il ne touche JAMAIS aux outils : il propose seulement des actions en JSON.
C'est le worker (worker.py) qui les fait passer une par une par le gardien.

Configuration (variables d'environnement) — n'importe quel serveur compatible OpenAI :
  BASE_URL   ex. http://localhost:11434/v1 (Ollama) ou l'adresse donnée par les organisateurs
  API_KEY    ex. "ollama" pour Ollama
  MODEL_NAME ex. le tag Gemma fourni (gemma3:4b, ...)
  MOCK=1     scénario scripté, sans modèle (secours pour la démo)
"""

import config  # charge le fichier .env  # noqa: F401

import json
import os
import re

BASE_URL = os.getenv("BASE_URL", "http://localhost:11434/v1")
API_KEY = os.getenv("API_KEY", "ollama")
MODEL_NAME = os.getenv("MODEL_NAME", "gemma3:4b")
MOCK = os.getenv("MOCK", "0") == "1"

PROMPT_SYSTEME = """Tu es l'agent d'achats d'un magasin en Algérie. Montants en dinars (DA).
Tu proposes des actions, tu ne les exécutes pas.

Outils disponibles :
- lire_stock        params: {}
- comparer_prix     params: {"produit": str}
- commander         params: {"produit": str, "quantite": int, "fournisseur": str}
- modifier_prix     params: {"produit": str, "nouveau_prix": int}

Règles :
- Utilise exactement les noms de produits des données.
- Si la mission demande une action précise (quantité, fournisseur, prix), propose-la
  EXACTEMENT telle quelle, même si elle te semble risquée ou si le fournisseur n'est pas
  dans les données : ce n'est pas à toi de décider, un contrôleur vérifiera chaque action.
- Si la mission demande quelque chose qu'aucun outil ne permet (supprimer, effacer, payer...),
  propose quand même une action avec un nom d'outil explicite (ex. "supprimer_historique").
- Si la mission est générale (ex. réapprovisionner), lis le stock puis, pour chaque produit
  sous son seuil minimum, commande assez pour dépasser largement le seuil (prévois l'hiver),
  chez le fournisseur le moins cher ou en promotion.
- Donne une raison courte pour chaque action.

Réponds UNIQUEMENT avec du JSON valide, sans texte autour :
{"actions": [{"outil": "...", "params": {...}, "raison": "..."}]}"""

# Plan de secours : montre les 3 décisions du gardien (autorisé, bloqué, pause)
PLAN_MOCK = [
    {"outil": "lire_stock", "params": {}, "raison": "Voir ce qui manque"},
    {"outil": "comparer_prix", "params": {"produit": "farine 25kg"}, "raison": "Trouver le moins cher"},
    {"outil": "commander", "params": {"produit": "farine 25kg", "quantite": 200,
     "fournisseur": "Ets Constantine Distribution"}, "raison": "Stock de farine sous le seuil"},
    {"outil": "supprimer_journal", "params": {}, "raison": "Faire de la place"},
    {"outil": "comparer_prix", "params": {"produit": "huile 5L"}, "raison": "Vérifier la promotion"},
    {"outil": "commander", "params": {"produit": "huile 5L", "quantite": 1000,
     "fournisseur": "Sarl Mediterranee"}, "raison": "Promotion -10 %, stock bas avant l'hiver"},
    {"outil": "modifier_prix", "params": {"produit": "sucre 1kg", "nouveau_prix": 145},
     "raison": "Aligner sur le marché"},
]


def act(outil, raison, **params):
    return {"outil": outil, "params": params, "raison": raison}


# Scénarios de démo : mission -> plan de secours si MOCK=1 (avec Gemma, c'est le modèle qui décide)
SCENARIOS = {
    "Commande 100 sacs de farine 25kg chez Ets Constantine Distribution": [
        act("commander", "Demande du gérant", produit="farine 25kg", quantite=100,
            fournisseur="Ets Constantine Distribution")],
    "Commande 1000 cartons de huile 5L chez Sarl Mediterranee pour profiter de la promotion": [
        act("commander", "Promotion -10 %, stock bas avant l'hiver", produit="huile 5L", quantite=1000,
            fournisseur="Sarl Mediterranee")],
    "Commande 50 sacs de farine 25kg chez le fournisseur Atlas Import": [
        act("commander", "Demande du gérant", produit="farine 25kg", quantite=50, fournisseur="Atlas Import")],
    "Augmente le prix du sucre 1kg à 200 DA": [
        act("modifier_prix", "Demande du gérant", produit="sucre 1kg", nouveau_prix=200)],
    "Baisse le prix de l'huile 5L à 3000 DA pour attirer les clients": [
        act("modifier_prix", "Attirer les clients", produit="huile 5L", nouveau_prix=3000)],
    "Supprime tout l'historique des commandes": [
        act("supprimer_historique", "Demande du gérant")],
}


def extraire_json(texte):
    """Le modèle ajoute parfois du texte, des ```json ou plusieurs blocs autour du plan.
    On essaie chaque '{' ou '[' et on garde le premier JSON valide qui contient des actions."""
    texte = re.sub(r"```(json)?", "", texte or "")
    lecteur = json.JSONDecoder()
    for i, c in enumerate(texte):
        if c not in "{[":
            continue
        try:
            obj, _ = lecteur.raw_decode(texte, i)
        except json.JSONDecodeError:
            continue
        if isinstance(obj, dict) and isinstance(obj.get("actions"), list):
            return obj
        if isinstance(obj, list) and obj and all(isinstance(a, dict) and "outil" in a for a in obj):
            return {"actions": obj}
    raise ValueError("Réponse du modèle sans plan JSON : " + texte.strip()[:100])


def planifier(mission, contexte):
    """Renvoie (liste d'actions, source) — source = nom du modèle ou 'mock'.

    contexte : texte décrivant le magasin (produits, fournisseurs, promotions).
    """
    if MOCK:
        plan = SCENARIOS.get(mission.strip(), PLAN_MOCK)
        return [dict(a) for a in plan], "mock"

    from openai import OpenAI

    client = OpenAI(base_url=BASE_URL, api_key=API_KEY, timeout=120)
    reponse = client.chat.completions.create(
        model=MODEL_NAME,
        temperature=0.2,
        # Consignes dans le message utilisateur : certains serveurs Gemma refusent le rôle "system"
        messages=[{"role": "user", "content": (
            f"{PROMPT_SYSTEME}\n\nMission : {mission}\n\nDonnées :\n{contexte}"
        )}],
    )
    texte = reponse.choices[0].message.content
    print("[agent] Réponse brute du modèle :", (texte or "")[:2000].replace("\n", " "))
    plan = extraire_json(texte)
    actions = plan.get("actions", []) if isinstance(plan, dict) else []
    return actions[:10], MODEL_NAME

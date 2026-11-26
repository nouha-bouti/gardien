"""Lambda « expiration » : lancée toutes les heures par Amazon EventBridge.

Refuse automatiquement les demandes restées sans réponse plus longtemps que la
limite du magasin (24 h par défaut) : une action risquée ne reste jamais en suspens.
"""

import json

import outils


def handler(_event=None, _context=None):
    resultat = outils.appel_api("POST", "/interne/expirer")
    print(json.dumps({"evenement": "expiration", **resultat}))
    return resultat

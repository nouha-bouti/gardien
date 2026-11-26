"""Lambda « import du catalogue » : déclenchée quand un fichier CSV arrive dans S3.

Le fichier est déposé par le tableau de bord sous la clé  magasin-<numéro>/<date>.csv
Colonnes : produit, stock, seuil_min, prix_vente, fournisseur, prix_achat
"""

import json
import re
import urllib.parse

import outils

TAILLE_MAX = 2_000_000  # 2 Mo


def handler(event, _context=None):
    resultats = []
    for record in event.get("Records", []):
        bucket = record["s3"]["bucket"]["name"]
        cle = urllib.parse.unquote_plus(record["s3"]["object"]["key"])
        trouve = re.match(r"magasin-(\d+)/", cle)
        if not trouve:
            print(f"[import] Clé ignorée (pas de magasin) : {cle}")
            continue
        if record["s3"]["object"].get("size", 0) > TAILLE_MAX:
            print(f"[import] Fichier trop gros ignoré : {cle}")
            continue

        brut = outils.s3().get_object(Bucket=bucket, Key=cle)["Body"].read()
        try:
            texte = brut.decode("utf-8")
        except UnicodeDecodeError:  # fichier enregistré par Excel sous Windows
            texte = brut.decode("cp1252")

        resultat = outils.appel_api("POST", "/interne/catalogue",
                                    {"magasin_id": int(trouve.group(1)), "csv": texte,
                                     "fichier": cle.rsplit("/", 1)[-1]})
        print(json.dumps({"evenement": "import", "cle": cle, **resultat}, ensure_ascii=False))
        resultats.append(resultat)
    return resultats

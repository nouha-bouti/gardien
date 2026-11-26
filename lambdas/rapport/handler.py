"""Lambda « rapport du soir » : lancée chaque jour à 19 h (heure d'Algérie) par EventBridge.

Pour chaque magasin : un PDF des dernières 24 h (actions autorisées, en attente,
bloquées, validées, refusées), archivé dans S3 et envoyé par email au validateur.
"""

import json
import os
import time
from email.message import EmailMessage
from email.utils import formatdate

import outils

BUCKET = os.getenv("FICHIERS_BUCKET", "")

LIBELLES = {"autorise": "Autorisée", "pause": "En attente", "bloque": "Bloquée",
            "valide": "Validée", "refuse": "Refusée"}
COULEURS = {"autorise": (4, 120, 87), "valide": (4, 120, 87), "pause": (29, 78, 216),
            "bloque": (185, 28, 28), "refuse": (185, 28, 28)}


def latin1(texte):
    """Les polices intégrées aux PDF ne connaissent que l'alphabet latin-1."""
    texte = str(texte or "")
    for a, b in {"→": "->", "≤": "<=", "≥": ">=", "’": "'", "«": '"', "»": '"', "…": "...",
                 "œ": "oe", "—": "-", "–": "-", " ": " ", " ": " "}.items():
        texte = texte.replace(a, b)
    return texte.encode("latin-1", "replace").decode("latin-1")


def da(n):
    return "" if n is None else f"{n:,}".replace(",", " ") + " DA"


def construire_pdf(magasin, date):
    from fpdf import FPDF

    pdf = FPDF()
    pdf.set_auto_page_break(True, margin=15)
    pdf.add_page()
    pdf.set_font("Helvetica", "B", 20)
    pdf.set_text_color(11, 31, 68)
    pdf.cell(0, 12, "gardien.", new_x="LMARGIN", new_y="NEXT")
    pdf.set_font("Helvetica", "", 12)
    pdf.set_text_color(74, 85, 104)
    pdf.cell(0, 7, latin1(f"Rapport du {date} · {magasin['nom']} · dernières 24 heures"),
             new_x="LMARGIN", new_y="NEXT")
    pdf.ln(6)

    # Les compteurs
    c = magasin["compteurs"]
    pdf.set_font("Helvetica", "B", 11)
    for cle in ("autorise", "valide", "pause", "bloque", "refuse"):
        pdf.set_text_color(*COULEURS[cle])
        pdf.cell(37, 16, latin1(f"{c.get(cle, 0)}  {LIBELLES[cle]}"), border=1, align="C")
    pdf.ln(24)

    # Le détail
    pdf.set_text_color(20, 22, 27)
    pdf.set_font("Helvetica", "", 9)
    if not magasin["lignes"]:
        pdf.cell(0, 8, latin1("Aucune action dans les dernières 24 heures."))
    else:
        with pdf.table(col_widths=(14, 70, 28, 24, 54), text_align=("LEFT", "LEFT", "RIGHT", "LEFT", "LEFT"),
                       line_height=6, first_row_as_headings=True) as table:
            table.row(["Heure", "Action", "Montant", "Décision", "Règle"])
            for l in magasin["lignes"]:
                table.row([l["heure"], latin1(l["titre"]), da(l["montant"]),
                           LIBELLES.get(l["decision"], l["decision"]), latin1(l["regle"])])
    return bytes(pdf.output())


def envoyer(magasin, pdf, date):
    msg = EmailMessage()
    msg["Subject"] = f"Rapport Gardien du {date} · {magasin['nom']}"
    msg["From"] = f"Gardien <{outils.expediteur()}>"
    msg["To"] = magasin["email_validateur"]
    msg["Date"] = formatdate(localtime=True)
    c = magasin["compteurs"]
    msg.set_content(f"Bonjour,\n\nRésumé des dernières 24 heures pour {magasin['nom']} :\n"
                    f"- autorisées : {c.get('autorise', 0)}\n- validées par vous : {c.get('valide', 0)}\n"
                    f"- en attente : {c.get('pause', 0)}\n- bloquées : {c.get('bloque', 0)}\n"
                    f"- refusées : {c.get('refuse', 0)}\n\nLe détail est dans le PDF joint.\n\nGardien")
    msg.add_attachment(pdf, maintype="application", subtype="pdf", filename=f"gardien-{date}.pdf")
    return outils.envoyer_email(msg)


def handler(_event=None, _context=None):
    date = time.strftime("%Y-%m-%d")
    resultats = []
    for magasin in outils.appel_api("GET", "/interne/rapport"):
        pdf = construire_pdf(magasin, date)
        if BUCKET:
            outils.s3().put_object(Bucket=BUCKET, Key=f"rapports/magasin-{magasin['id']}/{date}.pdf",
                                   Body=pdf, ContentType="application/pdf")
        statut = envoyer(magasin, pdf, date) if magasin.get("email_validateur") else "pas de validateur"
        resultats.append({"magasin": magasin["nom"], "statut": statut})
    print(json.dumps({"evenement": "rapport", "resultats": resultats}, ensure_ascii=False))
    return resultats

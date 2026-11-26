"""Email de validation par SMTP (Gmail), utilisé seulement en mode QUEUE_MODE=direct.

Sur AWS, c'est la Lambda « notifications » qui envoie l'email (Amazon SES).

Configuration (.env) :
  EMAIL_EXPEDITEUR    adresse Gmail qui envoie
  EMAIL_MOT_DE_PASSE  mot de passe d'application Gmail (16 lettres)
  SMTP_HOST / SMTP_PORT   par défaut smtp.gmail.com / 587
"""

import config  # noqa: F401

import io
import os
import smtplib
from email.message import EmailMessage
from email.utils import formatdate, make_msgid
from html import escape

EXPEDITEUR = os.getenv("EMAIL_EXPEDITEUR", "")
MOT_DE_PASSE = os.getenv("EMAIL_MOT_DE_PASSE", "").replace(" ", "")
SMTP_HOST = os.getenv("SMTP_HOST", "smtp.gmail.com")
SMTP_PORT = int(os.getenv("SMTP_PORT", "587"))


def active():
    return bool(EXPEDITEUR and MOT_DE_PASSE)


def da(n):
    return "—" if n is None else f"{n:,}".replace(",", " ") + " DA"


def qr_png(url):
    import qrcode

    buf = io.BytesIO()
    qrcode.make(url, box_size=10, border=2).save(buf, format="PNG")
    return buf.getvalue()


def construire(demande, lien, destinataire):
    titre, montant = demande["titre"], da(demande.get("montant"))
    msg = EmailMessage()
    msg["Subject"] = f"Validation demandée : {titre}"
    msg["From"] = f"Gardien <{EXPEDITEUR}>"
    msg["To"] = destinataire
    msg["Date"] = formatdate(localtime=True)
    msg["Message-ID"] = make_msgid(domain=EXPEDITEUR.split("@")[-1] or "gardien.local")
    msg.set_content(f"L'agent Gardien a besoin de votre accord pour : {titre} ({montant}).\n"
                    f"Scannez le QR code ou ouvrez : {lien}\n\nGardien")
    msg.add_alternative(f"""\
<div style="font-family:Arial,sans-serif;max-width:420px;margin:auto;padding:24px;color:#14161B;text-align:center">
  <p style="font-size:16px;margin:0 0 6px">L'agent <b>Gardien</b> a besoin de votre accord pour :</p>
  <p style="font-size:18px;font-weight:bold;margin:0 0 4px">{escape(titre)}</p>
  <p style="font-size:16px;margin:0 0 20px">{montant}</p>
  <a href="{lien}"><img src="cid:qr" width="220" height="220" alt="QR code de validation"></a>
  <p style="font-size:14px;color:#6B7280;margin:16px 0 0">Scannez ce QR code pour <b>accepter</b> ou <b>refuser</b>.</p>
</div>""", subtype="html")
    msg.get_payload()[1].add_related(qr_png(lien), maintype="image", subtype="png", cid="<qr>")
    return msg


def envoyer(demande, lien, destinataire):
    """Renvoie un texte de statut affiché sur le grand écran."""
    if not active():
        return "Email non configuré"
    if not destinataire:
        return "Aucun validateur configuré pour ce magasin"
    with smtplib.SMTP(SMTP_HOST, SMTP_PORT, timeout=20) as s:
        s.starttls()
        s.login(EXPEDITEUR, MOT_DE_PASSE)
        s.send_message(construire(demande, lien, destinataire))
    return f"Email envoyé à {destinataire}"

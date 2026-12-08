"""Lambda « notifications » : déclenchée par la file SQS « notifications ».

Pour chaque action en attente :
  1. génère le QR code (PNG) du lien de validation ;
  2. l'archive dans S3 (bucket privé) ;
  3. envoie l'email au validateur du magasin (Amazon SES) ;
  4. indique à l'API le statut de l'email (affiché sur le grand écran).

Si un message échoue, seul celui-là est renvoyé dans la file (ReportBatchItemFailures),
et après 3 échecs il part dans la file des messages en erreur (DLQ).
"""

import hashlib
import io
import json
import os
import time
from email.message import EmailMessage
from email.utils import formatdate, make_msgid
from html import escape

import outils

BUCKET = os.getenv("FICHIERS_BUCKET", "")


def da(n):
    return "—" if n is None else f"{n:,}".replace(",", " ") + " DA"


def qr_png(url):
    import qrcode
    from qrcode.image.pure import PyPNGImage  # 100 % Python : pas de bibliothèque native dans la Lambda

    buf = io.BytesIO()
    qrcode.make(url, image_factory=PyPNGImage, box_size=10, border=2).save(buf)
    return buf.getvalue()


def construire(d, png):
    msg = EmailMessage()
    msg["Subject"] = f"Validation demandée : {d['titre']}"
    msg["From"] = f"Gardien <{outils.expediteur()}>"
    msg["To"] = d["destinataire"]
    msg["Date"] = formatdate(localtime=True)
    msg["Message-ID"] = make_msgid(domain=(outils.expediteur().split("@")[-1] or "gardien.local"))
    msg.set_content(
        f"Bonjour,\n\nL'agent Gardien ({d.get('magasin', '')}) a besoin de votre accord pour : "
        f"{d['titre']} ({da(d.get('montant'))}).\nRaison du contrôle : {d.get('regle', '')}\n\n"
        f"Scannez le QR code ou ouvrez ce lien sur votre téléphone pour accepter ou refuser :\n{d['lien']}\n\nGardien")
    msg.add_alternative(f"""\
<div style="font-family:Arial,sans-serif;max-width:440px;margin:auto;padding:24px;color:#14161B;text-align:center">
  <p style="font-size:13px;color:#6B7280;margin:0 0 12px">{escape(d.get('magasin', ''))}</p>
  <p style="font-size:16px;margin:0 0 6px">L'agent <b>Gardien</b> a besoin de votre accord pour :</p>
  <p style="font-size:18px;font-weight:bold;margin:0 0 4px">{escape(d['titre'])}</p>
  <p style="font-size:16px;margin:0 0 6px">{da(d.get('montant'))}</p>
  <p style="font-size:13px;color:#1D4ED8;margin:0 0 20px">{escape(d.get('regle') or '')}</p>
  <a href="{escape(d['lien'])}"><img src="cid:qr" width="220" height="220" alt="QR code de validation"></a>
  <p style="font-size:14px;color:#6B7280;margin:16px 0 0">Scannez ce QR code pour <b>accepter</b> ou <b>refuser</b>.</p>
</div>""", subtype="html")
    msg.get_payload()[1].add_related(png, maintype="image", subtype="png", cid="<qr>")
    return msg


def traiter(d):
    png = qr_png(d["lien"])
    if BUCKET:
        nom = hashlib.sha256(d["jeton"].encode()).hexdigest()[:20]  # jamais le jeton en clair
        outils.s3().put_object(Bucket=BUCKET, Key=f"qr/{time.strftime('%Y/%m/%d')}/{nom}.png",
                               Body=png, ContentType="image/png")
    try:
        statut = outils.envoyer_email(construire(d, png))
    except Exception as erreur:  # noqa: BLE001
        outils.appel_api("POST", "/interne/email-statut",
                         {"jeton": d["jeton"], "statut": f"Échec de l'email : {str(erreur)[:150]}"})
        raise
    outils.appel_api("POST", "/interne/email-statut", {"jeton": d["jeton"], "statut": statut})
    print(json.dumps({"evenement": "email", "magasin": d.get("magasin"), "statut": statut}, ensure_ascii=False))


def handler(event, _context=None):
    echecs = []
    for record in event.get("Records", []):
        try:
            traiter(json.loads(record["body"]))
        except Exception as erreur:  # noqa: BLE001
            print(f"[notifications] Échec du message {record.get('messageId')} : {erreur}")
            echecs.append({"itemIdentifier": record["messageId"]})
    return {"batchItemFailures": echecs}

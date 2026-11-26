"""Worker de l'agent : lit les missions dans la file SQS « missions » et les exécute.

Pour chaque mission :
  1. l'agent (Gemma 4) propose un plan d'actions en JSON ;
  2. le gardien juge chaque action : autorisée, en attente ou bloquée ;
  3. une action en attente part dans la file « notifications » (email + QR code),
     et l'agent passe directement à l'action suivante.

Lancer :  python worker.py
"""

import config  # doit rester en PREMIER

import json
import os
import secrets
import signal
import threading
import time

import agent
import audit
import db
import donnees
import email_manager
import files
import gardien
import metriques

PAUSE_ENTRE_ACTIONS = float(os.getenv("PAUSE_ENTRE_ACTIONS", "1.5"))  # effet « en direct » à l'écran
MAX_ACTIONS = 10
METRICS_PORT = int(os.getenv("METRICS_PORT", "9100"))  # 0 = pas de serveur de métriques
_arret = threading.Event()


def url_publique():
    """Adresse du site (le Load Balancer sur AWS), utilisée dans le lien du QR code."""
    return (os.getenv("PUBLIC_URL") or "http://localhost:8000").rstrip("/")


def journaliser(cur, magasin_id, mission_id, titre, decision, detail="", montant=None, regle=None,
                raison_agent=None):
    cur.execute("""INSERT INTO journal (magasin_id, mission_id, titre, detail, decision, montant, regle, raison_agent)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, %s) RETURNING id""",
                (magasin_id, mission_id, titre, detail, decision, montant, regle, raison_agent))
    return cur.fetchone()["id"]


def log_decision(magasin_id, action, decision, regle):
    """Une ligne JSON par décision : CloudWatch en tire la métrique « ActionsBloquees »."""
    outil = action.get("outil") if isinstance(action, dict) else None
    print(json.dumps({"evenement": "decision", "magasin": magasin_id, "outil": outil,
                      "decision": decision, "regle": regle}, ensure_ascii=False), flush=True)


def notifier(message):
    """Envoie la demande de validation : file SQS (Lambda) ou email direct (mode sans AWS)."""
    if not files.direct():
        files.envoyer("notifications", message)
        return

    def envoyer():
        try:
            statut = email_manager.envoyer(message, message["lien"], message["destinataire"])
        except Exception as erreur:  # noqa: BLE001
            statut = f"Échec de l'email : {str(erreur)[:120]}"
        with db.transaction() as cur:
            cur.execute("UPDATE demandes SET email_statut = %s WHERE jeton = %s", (statut, message["jeton"]))

    threading.Thread(target=envoyer, daemon=True).start()


def demarrer_mission(mission_id):
    """Passe la mission à « en cours ». Renvoie ses infos, ou None si elle ne doit pas être traitée."""
    with db.transaction() as cur:
        cur.execute("""SELECT m.*, g.nom AS magasin, g.email_validateur
                       FROM missions m JOIN magasins g ON g.id = m.magasin_id
                       WHERE m.id = %s FOR UPDATE OF m""", (mission_id,))
        m = cur.fetchone()
        if m is None:
            return None
        if m["statut"] == "en_cours":  # message relivré après un plantage du worker
            cur.execute("UPDATE missions SET statut = 'erreur' WHERE id = %s", (mission_id,))
            journaliser(cur, m["magasin_id"], mission_id, "Mission interrompue", gardien.BLOQUE,
                        "Le worker a redémarré pendant la mission")
            return None
        if m["statut"] != "en_file":  # déjà traitée (SQS peut livrer un message deux fois)
            return None
        cur.execute("UPDATE missions SET statut = 'en_cours' WHERE id = %s", (mission_id,))
        journaliser(cur, m["magasin_id"], mission_id, m["texte"], "mission")
        contexte = donnees.contexte_pour_agent(cur, m["magasin_id"])
    return {**m, "contexte": contexte}


def juger(m, action):
    """Fait juger UNE action par le gardien, l'exécute si elle est autorisée, et l'enregistre."""
    magasin_id, mission_id = m["magasin_id"], m["id"]
    message = None
    with db.transaction() as cur:
        montant = donnees.calculer_montant(cur, magasin_id, action)
        decision, regle = gardien.verifier(action, montant, donnees.fournisseurs_connus(cur, magasin_id),
                                           donnees.infos_produits(cur, magasin_id),
                                           donnees.regles(cur, magasin_id))
        titre = donnees.decrire(action)
        raison_agent = str(action.get("raison", ""))[:300] if isinstance(action, dict) else ""

        if decision == gardien.PAUSE:
            journal_id = journaliser(cur, magasin_id, mission_id, titre, decision, "En attente de validation",
                                     montant, regle, raison_agent)
            jeton = secrets.token_urlsafe(16)  # secret : seul le QR code le contient
            fournisseur = (action.get("params") or {}).get("fournisseur") or "—"
            statut_email = "Envoi de l'email…" if m["email_validateur"] else "Aucun validateur configuré"
            cur.execute("""INSERT INTO demandes (jeton, magasin_id, journal_id, action, fournisseur, email_statut)
                           VALUES (%s, %s, %s, %s, %s, %s)""",
                        (jeton, magasin_id, journal_id, json.dumps(action, ensure_ascii=False),
                         fournisseur, statut_email))
            if m["email_validateur"]:
                message = {"jeton": jeton, "magasin": m["magasin"], "destinataire": m["email_validateur"],
                           "titre": titre, "montant": montant, "regle": regle, "raison_agent": raison_agent,
                           "fournisseur": fournisseur, "lien": f"{url_publique()}/telephone.html?jeton={jeton}"}
        else:
            detail = donnees.executer(cur, magasin_id, action) if decision == gardien.AUTORISE else regle
            journaliser(cur, magasin_id, mission_id, titre, decision, detail, montant, regle, raison_agent)

    log_decision(magasin_id, action, decision, regle)
    metriques.DECISIONS.labels(decision).inc()
    audit.enregistrer(magasin_id, "decision_gardien", decision=decision, titre=titre, montant=montant,
                      regle=regle, outil=action.get("outil") if isinstance(action, dict) else None,
                      mission_id=mission_id)
    if message:  # après le COMMIT : la Lambda trouvera bien la demande en base
        notifier(message)


def traiter_mission(mission_id):
    """Renvoie le résultat : « ignoree », « erreur_agent » ou « terminee »."""
    m = demarrer_mission(mission_id)
    if m is None:
        return "ignoree"
    print(f"[worker] Mission {mission_id} ({m['magasin']}) : {m['texte']}", flush=True)

    try:
        actions, source = agent.planifier(m["texte"], m["contexte"])
    except Exception as erreur:  # modèle injoignable, JSON invalide...
        with db.transaction() as cur:
            journaliser(cur, m["magasin_id"], mission_id, "Erreur de l'agent", gardien.BLOQUE, str(erreur)[:160])
            cur.execute("UPDATE missions SET statut = 'erreur' WHERE id = %s", (mission_id,))
        print(f"[worker] Erreur de l'agent : {erreur}", flush=True)
        return "erreur_agent"

    with db.transaction() as cur:
        cur.execute("UPDATE missions SET modele = %s WHERE id = %s", (source, mission_id))

    for action in actions[:MAX_ACTIONS]:
        time.sleep(PAUSE_ENTRE_ACTIONS)
        juger(m, action)  # l'agent N'ATTEND PAS une action en pause : il passe à la suivante

    with db.transaction() as cur:
        cur.execute("""SELECT count(*) AS n FROM demandes d JOIN journal j ON j.id = d.journal_id
                       WHERE j.mission_id = %s AND d.statut = 'en_attente'""", (mission_id,))
        n = cur.fetchone()["n"]
        journaliser(cur, m["magasin_id"], mission_id, "Mission terminée", "fin",
                    f"{n} action(s) en attente de validation" if n else "")
        cur.execute("UPDATE missions SET statut = 'terminee' WHERE id = %s", (mission_id,))
    return "terminee"


def traiter_en_securite(mission_id):
    debut = time.monotonic()
    try:
        resultat = traiter_mission(mission_id)
    except Exception as erreur:  # noqa: BLE001  une mission ratée ne doit pas arrêter le worker
        resultat = "echec"
        print(f"[worker] Mission {mission_id} en échec : {erreur}", flush=True)
        with db.transaction() as cur:
            cur.execute("UPDATE missions SET statut = 'erreur' WHERE id = %s AND statut <> 'terminee'",
                        (mission_id,))
    if resultat != "ignoree":  # message SQS en double : rien n'a été fait
        metriques.MISSIONS.labels(resultat).inc()
        metriques.DUREE_MISSION.observe(time.monotonic() - debut)


def boucle():
    # D'abord les métriques (Prometheus + sonde liveness de Kubernetes) : le pod est déclaré
    # « vivant » même pendant les secondes où il attend que la base démarre.
    metriques.demarrer_serveur(METRICS_PORT)
    db.initialiser()
    print(f"[worker] Prêt · modèle : {'MOCK' if agent.MOCK else agent.MODEL_NAME}", flush=True)
    # Arrêt propre : Kubernetes envoie SIGTERM avant d'arrêter un pod (mise à jour, réduction du HPA)
    signal.signal(signal.SIGTERM, lambda *_: _arret.set())
    while not _arret.is_set():
        metriques.DERNIER_TOUR.set_to_current_time()
        try:
            messages = files.recevoir("missions", attente=20)
        except Exception as erreur:  # noqa: BLE001  file momentanément injoignable
            print(f"[worker] File injoignable : {str(erreur)[:120]}", flush=True)
            time.sleep(5)
            continue
        for corps, recu in messages:
            traiter_en_securite(int(corps["mission_id"]))
            files.supprimer("missions", recu)


if __name__ == "__main__":
    boucle()

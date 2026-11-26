"""API de Gardien (FastAPI). Toutes les routes commencent par /api.

Dans Kubernetes (Minikube en local, Amazon EKS sur AWS), le pod « web » (nginx) sert les
pages et envoie /api/* vers cette API. L'API ne fait jamais travailler l'agent elle-même :
elle dépose la mission dans la file SQS « missions », et le worker s'en occupe.

Routes pour Kubernetes et Prometheus :
  /api/vivant    sonde liveness  : le programme répond-il ? (sans toucher à la base)
  /api/sante     sonde readiness : peut-il servir des requêtes ? (vérifie la base)
  /api/metrics   métriques lues par Prometheus (bloquée depuis Internet par nginx)

Lancer en local :  python -m uvicorn api:app --port 8000
"""

import config  # doit rester en PREMIER

import os
import secrets
import threading
import time
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse, Response
from pydantic import BaseModel, Field
from starlette.routing import Match

import agent
import audit
import db
import donnees
import files
import gardien
import metriques
from auth import service_interne, utilisateur

FRONTEND = Path(os.getenv("FRONTEND_DIR", Path(__file__).parent.parent / "frontend"))
ORIGIN_SECRET = os.getenv("ORIGIN_SECRET", "")
CATALOGUE_BUCKET = os.getenv("CATALOGUE_BUCKET", "")


@asynccontextmanager
async def demarrage(_app):
    db.initialiser()
    if files.direct():  # mode sans AWS : le worker tourne dans le même programme
        print("[api] QUEUE_MODE=direct : le worker tourne dans l'API")
    yield


app = FastAPI(title="Gardien", lifespan=demarrage, docs_url="/api/docs", openapi_url="/api/openapi.json")


ROUTES_TECHNIQUES = {"/api/sante", "/api/vivant", "/api/metrics"}  # sondes et Prometheus


def modele_route(request):
    """« /api/demande » plutôt que l'adresse complète : une seule série par route."""
    route = request.scope.get("route")
    if route is None:
        for candidate in app.router.routes:
            if candidate.matches(request.scope)[0] == Match.FULL:
                route = candidate
                break
    return getattr(route, "path", None) or "autre"


@app.middleware("http")
async def seulement_via_cloudfront(request: Request, suite):
    """Optionnel (ORIGIN_SECRET) : un proxy devant l'API ajoute un en-tête secret,
    et on refuse les accès directs. Vide dans Kubernetes."""
    chemin = request.url.path
    if ORIGIN_SECRET and chemin.startswith("/api") and chemin not in ROUTES_TECHNIQUES:
        if not secrets.compare_digest(request.headers.get("x-origin-secret", ""), ORIGIN_SECRET):
            return JSONResponse({"detail": "Accès direct interdit"}, status_code=403)
    return await suite(request)


@app.middleware("http")
async def mesurer(request: Request, suite):
    """Compte chaque requête et mesure son temps de réponse (métriques Prometheus).
    On utilise le modèle de la route (/api/demande) et pas l'adresse réelle,
    pour ne pas créer une série par jeton ou par valeur."""
    debut = time.perf_counter()
    reponse = await suite(request)
    route = modele_route(request)
    metriques.REQUETES.labels(request.method, route, str(reponse.status_code)).inc()
    metriques.DUREE_REQUETE.labels(route).observe(time.perf_counter() - debut)
    return reponse


# --- Modèles ----------------------------------------------------------------------

class Mission(BaseModel):
    texte: str = Field(min_length=3, max_length=500)


class Decision(BaseModel):
    jeton: str
    choix: str  # "approve" ou "reject"


class Regles(BaseModel):
    seuil_da: int = Field(ge=1_000, le=1_000_000_000)
    variation_max: float = Field(ge=0.01, le=5)
    expiration_heures: int = Field(ge=1, le=720)


class Catalogue(BaseModel):
    csv: str = Field(max_length=2_000_000)
    fichier: str = "catalogue.csv"


class CatalogueInterne(Catalogue):
    magasin_id: int


class StatutEmail(BaseModel):
    jeton: str
    statut: str = Field(max_length=200)


# --- Routes publiques -------------------------------------------------------------

@app.get("/api/vivant")
def vivant():
    """Sonde liveness : ne touche PAS à la base. Si la base tombe, Kubernetes ne doit pas
    redémarrer tous les pods de l'API en boucle : il doit juste arrêter de leur envoyer du trafic."""
    return {"ok": True}


@app.get("/api/sante")
def sante():
    """Sonde readiness : l'API est prête seulement si la base répond."""
    with db.transaction() as cur:
        cur.execute("SELECT 1")
    return {"ok": True}


@app.get("/api/metrics", include_in_schema=False)
def metrics():
    contenu, type_contenu = metriques.page()
    return Response(contenu, media_type=type_contenu)


@app.get("/api/moi")
def moi(u=Depends(utilisateur)):
    return {**u, "depot_s3": bool(CATALOGUE_BUCKET), "auth": os.getenv("AUTH_MODE", "dev")}


@app.get("/api/dev/utilisateurs")
def utilisateurs_dev():
    """Liste de connexion rapide, seulement en mode dev."""
    if os.getenv("AUTH_MODE", "dev") != "dev":
        raise HTTPException(404)
    with db.transaction() as cur:
        cur.execute("""SELECT u.email, m.nom AS magasin FROM utilisateurs u
                       JOIN magasins m ON m.id = u.magasin_id ORDER BY m.id, u.email""")
        return cur.fetchall()


@app.get("/api/scenarios")
def scenarios(_u=Depends(utilisateur)):
    m = list(agent.SCENARIOS)
    return [
        {"nom": "Petite commande", "attendu": "Autorisée", "mission": m[0]},
        {"nom": "Gros montant", "attendu": "Pause", "mission": m[1]},
        {"nom": "Nouveau fournisseur", "attendu": "Pause", "mission": m[2]},
        {"nom": "Prix +43 %", "attendu": "Pause", "mission": m[3]},
        {"nom": "Vente à perte", "attendu": "Bloquée", "mission": m[4]},
        {"nom": "Action inconnue", "attendu": "Bloquée", "mission": m[5]},
        {"nom": "Mission complète", "attendu": "Tout", "mission": "Réapprovisionne le magasin pour l'hiver"},
    ]


@app.post("/api/missions")
def lancer_mission(mission: Mission, u=Depends(utilisateur)):
    with db.transaction() as cur:
        cur.execute("""SELECT count(*) AS n FROM missions
                       WHERE magasin_id = %s AND statut IN ('en_file', 'en_cours')""", (u["magasin_id"],))
        if cur.fetchone()["n"] >= 3:
            raise HTTPException(429, "Trop de missions en cours pour ce magasin")
        cur.execute("INSERT INTO missions (magasin_id, texte, cree_par) VALUES (%s, %s, %s) RETURNING id",
                    (u["magasin_id"], mission.texte.strip(), u["email"]))
        mission_id = cur.fetchone()["id"]

    if files.direct():
        import worker  # import tardif : évite une boucle d'imports

        threading.Thread(target=worker.traiter_en_securite, args=(mission_id,), daemon=True).start()
    else:
        files.envoyer("missions", {"mission_id": mission_id, "magasin_id": u["magasin_id"]})
    return {"ok": True, "mission_id": mission_id}


@app.get("/api/etat")
def lire_etat(u=Depends(utilisateur)):
    m = u["magasin_id"]
    with db.transaction() as cur:
        cur.execute("""SELECT id, titre, detail, decision, montant, regle, raison_agent,
                              to_char(cree_le AT TIME ZONE 'Africa/Algiers', 'HH24:MI:SS') AS heure
                       FROM (SELECT * FROM journal WHERE magasin_id = %s ORDER BY id DESC LIMIT 200) j
                       ORDER BY id""", (m,))
        journal = cur.fetchall()
        cur.execute("""SELECT j.id, j.titre, j.montant, j.regle, j.raison_agent, d.fournisseur,
                              d.email_statut AS email, extract(epoch FROM d.cree_le) AS depuis
                       FROM demandes d JOIN journal j ON j.id = d.journal_id
                       WHERE d.magasin_id = %s AND d.statut = 'en_attente' ORDER BY d.cree_le""", (m,))
        en_attente = cur.fetchall()
        cur.execute("""SELECT count(*) FILTER (WHERE decision IN ('autorise', 'valide')) AS autorisees,
                              count(*) FILTER (WHERE decision IN ('bloque', 'refuse')) AS bloquees
                       FROM journal WHERE magasin_id = %s""", (m,))
        compteurs = cur.fetchone()
        cur.execute("""SELECT texte, statut, modele FROM missions WHERE magasin_id = %s
                       ORDER BY id DESC LIMIT 1""", (m,))
        derniere = cur.fetchone() or {}
        cur.execute("""SELECT count(*) AS n FROM missions
                       WHERE magasin_id = %s AND statut IN ('en_file', 'en_cours')""", (m,))
        actives = cur.fetchone()["n"]

    for a in en_attente:
        a["depuis"] = float(a["depuis"])
    return {"statut": "actif" if actives else "pret", "mission": derniere.get("texte"),
            "modele": derniere.get("modele"), "journal": journal, "en_attente": en_attente,
            "compteurs": {**compteurs, "en_attente": len(en_attente)}, "maintenant": time.time(),
            "magasin": u["magasin"]}


@app.get("/api/historique")
def historique(u=Depends(utilisateur)):
    """Piste d'audit : toutes les demandes de validation et qui a décidé quoi."""
    with db.transaction() as cur:
        cur.execute("""SELECT j.titre, j.montant, j.regle, d.statut, d.decide_par,
                              to_char(d.cree_le AT TIME ZONE 'Africa/Algiers', 'DD/MM HH24:MI') AS demande_le,
                              to_char(d.decide_le AT TIME ZONE 'Africa/Algiers', 'DD/MM HH24:MI') AS decide_le
                       FROM demandes d JOIN journal j ON j.id = d.journal_id
                       WHERE d.magasin_id = %s ORDER BY d.cree_le DESC LIMIT 100""", (u["magasin_id"],))
        return cur.fetchall()


@app.get("/api/audit")
def lire_audit(limite: int = 50, u=Depends(utilisateur)):
    """Journal d'audit du magasin, lu dans DynamoDB (requête Query, du plus récent au plus ancien)."""
    if not audit.actif():
        return {"actif": False, "lignes": []}
    try:
        lignes = audit.lister(u["magasin_id"], min(max(limite, 1), 200))
    except Exception as erreur:  # noqa: BLE001
        raise HTTPException(503, f"DynamoDB injoignable : {str(erreur)[:120]}") from erreur
    return {"actif": True, "table": audit.TABLE, "lignes": lignes}


@app.get("/api/regles")
def lire_regles(u=Depends(utilisateur)):
    with db.transaction() as cur:
        return donnees.regles(cur, u["magasin_id"])


@app.put("/api/regles")
def changer_regles(r: Regles, u=Depends(utilisateur)):
    with db.transaction() as cur:
        cur.execute("""INSERT INTO regles (magasin_id, seuil_da, variation_max, expiration_heures)
                       VALUES (%s, %s, %s, %s) ON CONFLICT (magasin_id) DO UPDATE
                       SET seuil_da = EXCLUDED.seuil_da, variation_max = EXCLUDED.variation_max,
                           expiration_heures = EXCLUDED.expiration_heures""",
                    (u["magasin_id"], r.seuil_da, r.variation_max, r.expiration_heures))
        cur.execute("INSERT INTO journal (magasin_id, titre, detail, decision) VALUES (%s, %s, %s, 'info')",
                    (u["magasin_id"], "Règles modifiées",
                     f"Seuil {r.seuil_da:,} DA · variation {round(r.variation_max * 100)} % · "
                     f"expiration {r.expiration_heures} h · par {u['email']}".replace(",", " ")))
    return {"ok": True}


@app.get("/api/catalogue")
def lire_catalogue(u=Depends(utilisateur)):
    with db.transaction() as cur:
        cur.execute("SELECT nom, stock, seuil_min, prix_vente FROM produits WHERE magasin_id = %s ORDER BY nom",
                    (u["magasin_id"],))
        produits = cur.fetchall()
        cur.execute("SELECT fournisseur, produit, prix_achat FROM offres WHERE magasin_id = %s "
                    "ORDER BY produit, prix_achat", (u["magasin_id"],))
        return {"produits": produits, "offres": cur.fetchall()}


@app.post("/api/catalogue/url-depot")
def url_depot(u=Depends(utilisateur)):
    """Lien S3 pré-signé (5 min) : le navigateur dépose le CSV directement dans S3,
    ce qui déclenche la Lambda d'import."""
    if not CATALOGUE_BUCKET:
        raise HTTPException(404, "Dépôt S3 non configuré : utilisez l'import direct")
    import boto3

    cle = f"magasin-{u['magasin_id']}/{time.strftime('%Y%m%d-%H%M%S')}.csv"
    url = boto3.client("s3").generate_presigned_url(
        "put_object", Params={"Bucket": CATALOGUE_BUCKET, "Key": cle, "ContentType": "text/csv"}, ExpiresIn=300)
    return {"url": url, "cle": cle}


@app.post("/api/catalogue")
def importer_direct(c: Catalogue, u=Depends(utilisateur)):
    """Import sans S3 (en local)."""
    return importer(u["magasin_id"], c.csv, c.fichier)


@app.post("/api/reinitialiser")
def reinitialiser(u=Depends(utilisateur)):
    with db.transaction() as cur:
        cur.execute("""SELECT count(*) AS n FROM missions
                       WHERE magasin_id = %s AND statut IN ('en_file', 'en_cours')""", (u["magasin_id"],))
        if cur.fetchone()["n"]:
            raise HTTPException(409, "Attendez la fin de la mission")
        cur.execute("DELETE FROM journal WHERE magasin_id = %s", (u["magasin_id"],))
        cur.execute("DELETE FROM missions WHERE magasin_id = %s", (u["magasin_id"],))
        db.charger_catalogue_demo(cur, u["magasin_id"])
    return {"ok": True}


# --- Page téléphone (pas de connexion : le jeton secret du QR code suffit) ---------

@app.get("/api/demande")
def lire_demande(jeton: str):
    with db.transaction() as cur:
        cur.execute("""SELECT d.statut, j.titre, j.montant, j.regle, j.raison_agent, d.fournisseur, m.nom AS magasin
                       FROM demandes d JOIN journal j ON j.id = d.journal_id JOIN magasins m ON m.id = d.magasin_id
                       WHERE d.jeton = %s""", (jeton,))
        d = cur.fetchone()
    if d is None:
        raise HTTPException(404, "Demande inconnue")
    if d["statut"] == "en_attente":
        return d
    choix = {"valide": "approve", "refuse": "reject"}.get(d["statut"], "expire")
    return {**d, "statut": "traitee", "choix": choix}


@app.post("/api/decision")
def decider(d: Decision, request: Request):
    if d.choix not in ("approve", "reject"):
        raise HTTPException(400, "choix = approve ou reject")
    with db.transaction() as cur:
        cur.execute("SELECT * FROM demandes WHERE jeton = %s FOR UPDATE", (d.jeton,))
        demande = cur.fetchone()
        if demande is None or demande["statut"] != "en_attente":
            raise HTTPException(404, "Demande inconnue, expirée ou déjà traitée")
        cur.execute("SELECT titre, montant, regle FROM journal WHERE id = %s", (demande["journal_id"],))
        ligne = cur.fetchone() or {}
        if d.choix == "approve":
            resultat = donnees.executer(cur, demande["magasin_id"], demande["action"])
            statut, decision, detail = "valide", "valide", "Accepté · " + resultat
        else:
            statut, decision, detail = "refuse", "refuse", "Refusé · action annulée"
        appareil = (request.headers.get("user-agent") or "")[:60]
        cur.execute("""UPDATE demandes SET statut = %s, decide_le = now(), decide_par = %s
                       WHERE jeton = %s""", (statut, f"QR code · {appareil}", d.jeton))
        cur.execute("UPDATE journal SET decision = %s, detail = %s WHERE id = %s",
                    (decision, detail, demande["journal_id"]))
    print(f'{{"evenement": "validation", "magasin": {demande["magasin_id"]}, "choix": "{d.choix}"}}', flush=True)

    # Après le COMMIT : métriques et audit (jamais le jeton, qui est secret)
    delai = time.time() - demande["cree_le"].timestamp()
    metriques.VALIDATIONS.labels(d.choix).inc()
    metriques.DELAI_VALIDATION.observe(delai)
    audit.enregistrer(demande["magasin_id"], "decision_manager", choix=d.choix, titre=ligne.get("titre"),
                      montant=ligne.get("montant"), regle=ligne.get("regle"),
                      fournisseur=demande.get("fournisseur"), delai_secondes=round(delai, 1),
                      decide_par="QR code")
    return {"ok": True}


# --- Routes internes (appelées par les Lambda) -------------------------------------

def importer(magasin_id, texte, fichier):
    with db.transaction() as cur:
        cur.execute("SELECT 1 FROM magasins WHERE id = %s", (magasin_id,))
        if cur.fetchone() is None:
            raise HTTPException(404, "Magasin inconnu")
        resultat = donnees.importer_catalogue(cur, magasin_id, texte)
        detail = f"{resultat['lignes_importees']} ligne(s), {resultat['produits']} produit(s)"
        if resultat["erreurs"]:
            detail += f" · {len(resultat['erreurs'])} erreur(s) : {resultat['erreurs'][0]}"
        decision = "info" if resultat["lignes_importees"] else gardien.BLOQUE
        cur.execute("INSERT INTO journal (magasin_id, titre, detail, decision) VALUES (%s, %s, %s, %s)",
                    (magasin_id, f"Catalogue importé · {fichier}", detail, decision))
    return resultat


@app.post("/api/interne/catalogue", dependencies=[Depends(service_interne)])
def importer_interne(c: CatalogueInterne):
    return importer(c.magasin_id, c.csv, c.fichier)


@app.post("/api/interne/email-statut", dependencies=[Depends(service_interne)])
def statut_email(s: StatutEmail):
    with db.transaction() as cur:
        cur.execute("UPDATE demandes SET email_statut = %s WHERE jeton = %s", (s.statut, s.jeton))
    return {"ok": True}


@app.post("/api/interne/expirer", dependencies=[Depends(service_interne)])
def expirer():
    """Refuse automatiquement les demandes restées sans réponse trop longtemps."""
    with db.transaction() as cur:
        cur.execute("""UPDATE demandes d SET statut = 'expire', decide_le = now(), decide_par = 'expiration'
                       FROM regles r
                       WHERE r.magasin_id = d.magasin_id AND d.statut = 'en_attente'
                         AND d.cree_le < now() - make_interval(hours => r.expiration_heures)
                       RETURNING d.journal_id, d.magasin_id, r.expiration_heures""")
        expirees = cur.fetchall()
        for e in expirees:
            cur.execute("UPDATE journal SET decision = 'refuse', detail = %s WHERE id = %s",
                        (f"Expirée · aucune réponse sous {e['expiration_heures']} h", e["journal_id"]))
    for e in expirees:
        metriques.VALIDATIONS.labels("expire").inc()
        audit.enregistrer(e["magasin_id"], "expiration", choix="expire",
                          detail=f"Aucune réponse sous {e['expiration_heures']} h")
    return {"expirees": len(expirees)}


@app.get("/api/interne/rapport", dependencies=[Depends(service_interne)])
def donnees_rapport():
    """Résumé des dernières 24 h, magasin par magasin, pour le rapport PDF du soir."""
    resultat = []
    with db.transaction() as cur:
        cur.execute("SELECT id, nom, email_validateur FROM magasins ORDER BY id")
        for m in cur.fetchall():
            cur.execute("""SELECT decision, count(*) AS n FROM journal
                           WHERE magasin_id = %s AND cree_le > now() - interval '24 hours'
                             AND decision IN ('autorise', 'pause', 'bloque', 'valide', 'refuse')
                           GROUP BY decision""", (m["id"],))
            compteurs = {r["decision"]: r["n"] for r in cur.fetchall()}
            cur.execute("""SELECT to_char(cree_le AT TIME ZONE 'Africa/Algiers', 'HH24:MI') AS heure,
                                  titre, decision, montant, coalesce(regle, '') AS regle
                           FROM journal WHERE magasin_id = %s AND cree_le > now() - interval '24 hours'
                             AND decision IN ('autorise', 'pause', 'bloque', 'valide', 'refuse')
                           ORDER BY id DESC LIMIT 60""", (m["id"],))
            resultat.append({**m, "compteurs": compteurs, "lignes": cur.fetchall()})
    return resultat


# --- Pages, seulement si on lance l'API seule (sinon elles sont servies par nginx) ---

if FRONTEND.is_dir() and os.getenv("SERVIR_FRONTEND", "1") == "1":
    from fastapi.staticfiles import StaticFiles

    app.mount("/", StaticFiles(directory=FRONTEND, html=True), name="pages")

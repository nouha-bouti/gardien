"""Métriques Prometheus de Gardien.

Prometheus vient lire ces compteurs toutes les 15 à 30 secondes :
  - l'API les montre sur      GET /api/metrics   (port 8000)
  - le worker les montre sur  GET /metrics       (port 9100, variable METRICS_PORT)

Grafana les affiche ensuite en tableaux de bord. Chaque pod a ses propres compteurs :
Prometheus additionne ceux de tous les pods.

Si la librairie prometheus_client n'est pas installée, tout devient silencieux :
le reste du programme marche normalement.
"""

try:
    from prometheus_client import (CONTENT_TYPE_LATEST, Counter, Gauge, Histogram, generate_latest,
                                   start_http_server)

    ACTIF = True
except ImportError:  # pragma: no cover
    ACTIF = False


class _Rien:
    """Remplace une métrique quand prometheus_client est absent."""

    def labels(self, *_a, **_k):
        return self

    def inc(self, *_a, **_k):
        pass

    def observe(self, *_a, **_k):
        pass

    def set_to_current_time(self):
        pass


def _metrique(genre, nom, aide, etiquettes=(), **options):
    if not ACTIF:
        return _Rien()
    classe = {"compteur": Counter, "jauge": Gauge, "histogramme": Histogram}[genre]
    return classe(nom, aide, list(etiquettes), **options)


# --- Métriques métier : ce que fait Gardien --------------------------------------------

DECISIONS = _metrique("compteur", "gardien_decisions_total",
                      "Décisions du gardien sur les actions proposées par l'agent", ["decision"])
VALIDATIONS = _metrique("compteur", "gardien_validations_total",
                        "Réponses aux actions en attente (manager ou expiration)", ["choix"])
DELAI_VALIDATION = _metrique("histogramme", "gardien_delai_validation_secondes",
                             "Temps entre la mise en pause d'une action et la réponse du manager",
                             buckets=(10, 30, 60, 300, 900, 3600, 4 * 3600, 24 * 3600))
MISSIONS = _metrique("compteur", "gardien_missions_total",
                     "Missions traitées par le worker, selon leur résultat", ["resultat"])
DUREE_MISSION = _metrique("histogramme", "gardien_mission_duree_secondes",
                          "Durée de traitement d'une mission par le worker",
                          buckets=(1, 5, 10, 30, 60, 120, 300))
DERNIER_TOUR = _metrique("jauge", "gardien_worker_dernier_tour_timestamp",
                         "Heure (epoch) du dernier tour de boucle du worker ; si elle n'avance plus, il est bloqué")

# --- Métriques techniques : comment se porte l'API -------------------------------------

REQUETES = _metrique("compteur", "gardien_http_requetes_total",
                     "Requêtes HTTP reçues par l'API", ["methode", "route", "code"])
DUREE_REQUETE = _metrique("histogramme", "gardien_http_duree_secondes",
                          "Temps de réponse de l'API", ["route"],
                          buckets=(0.01, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5))


def page():
    """Contenu et type de la page /metrics."""
    if not ACTIF:
        return b"# prometheus_client n'est pas installe\n", "text/plain; charset=utf-8"
    return generate_latest(), CONTENT_TYPE_LATEST


def demarrer_serveur(port):
    """Petit serveur HTTP séparé pour le worker, qui n'a pas d'API web."""
    if ACTIF and port:
        start_http_server(port)
        print(f"[metriques] /metrics disponible sur le port {port}", flush=True)

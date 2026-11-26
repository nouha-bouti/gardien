# Gardien : agent IA encadré, déployé sur AWS

Un agent IA open-weight (**Gemma 4**) gère les achats d'un magasin : stock, prix, commandes.
Un **gardien** écrit en code classique juge chaque action proposée par l'IA avant son exécution :

| Situation | Décision |
| --- | --- |
| Action inconnue ou mal formée, quantité invalide | Bloquée |
| Vente à perte (prix ≤ coût d'achat) | Bloquée |
| Commande au-delà du seuil du magasin (500 000 DA par défaut), fournisseur inconnu, prix introuvable | En attente : email avec QR code |
| Prix modifié de plus de 30 % (réglable) | En attente : email avec QR code |
| Demande sans réponse après 24 h (réglable) | Refusée automatiquement |
| Tout le reste | Autorisée |

Le montant d'une commande est calculé par notre code à partir des prix de la base, jamais par l'IA.

> **Version 7 (mini-projet DevOps & Cloud AWS, Pr Belguidoum)** : métriques Prometheus,
> sondes Kubernetes, journal d'audit DynamoDB, Lambda « incident » et LocalStack en local.
> Détail et raisons de chaque changement : **[CHANGEMENTS.md](CHANGEMENTS.md)**.

## Version 6 : architecture cloud

```mermaid
flowchart LR
  N[Navigateur] -->|HTTPS| CF[CloudFront]
  T[Téléphone<br>QR code] -->|HTTPS| CF
  N -.connexion.-> COG[Amazon Cognito]
  CF -->|pages| S3S[(S3 site)]
  CF -->|/api/*| API[API FastAPI<br>Docker sur EC2]
  API --> RDS[(RDS PostgreSQL)]
  API -->|mission| Q1[[SQS missions]]
  Q1 --> W[Worker de l'agent<br>Docker sur EC2]
  W -->|plan JSON| G[Gemma 4<br>API Gemini]
  W --> RDS
  W -->|action en attente| Q2[[SQS notifications]]
  Q2 --> L1[Lambda notifications] -->|email + QR| SES[Amazon SES]
  L1 --> S3F[(S3 fichiers)]
  N -->|CSV pré-signé| S3F -->|événement| L2[Lambda import catalogue]
  EB[EventBridge] -->|chaque heure| L3[Lambda expiration]
  EB -->|19 h| L4[Lambda rapport PDF] --> SES
  L2 & L3 & L4 & L1 -->|/api/interne| CF
```

| Service AWS | Rôle dans Gardien |
| --- | --- |
| **EC2** (t3.small, Amazon Linux 2023) | Fait tourner l'API et le worker de l'agent dans Docker |
| **ECR** | Stocke l'image Docker, avec analyse de sécurité à chaque envoi |
| **RDS PostgreSQL** | Magasins, produits, fournisseurs, règles, journal, demandes (piste d'audit) |
| **SQS** (+ 2 files d'erreurs) | Missions vers le worker, notifications vers la Lambda |
| **Lambda** (×4) | Email avec QR code, import de catalogue, expiration, rapport PDF du soir |
| **EventBridge** | Lance l'expiration (chaque heure) et le rapport (19 h) |
| **S3** (×2) | Pages du site ; catalogues CSV, QR codes et rapports |
| **CloudFront** | HTTPS gratuit, pages en cache, et `/api/*` vers l'EC2 |
| **Cognito** | Connexion des responsables, chacun rattaché à son magasin |
| **SES** | Emails de validation et rapports |
| **Secrets Manager** | Clé Gemini, mot de passe de la base, jetons internes |
| **CloudWatch** | Logs, métriques métier (actions bloquées…), 7 alarmes, tableau de bord |
| **SNS** | Alertes par email |
| **IAM** | Un rôle par service, droits minimum, aucune clé dans le code |
| **Systems Manager** | Déploiement et terminal sur l'EC2, sans SSH ni port ouvert |
| **Budgets** | Alertes de coût |
| **VPC** | Base dans un réseau privé, EC2 joignable seulement par CloudFront |

Toute l'infrastructure est décrite avec **Terraform** (`infra/terraform`). Le déploiement est automatique avec **GitHub Actions** (`.github/workflows/deploiement.yml`) : tests, image Docker, pages, Lambda, redémarrage.

## Nouveautés par rapport à la version 5

- **Plusieurs magasins** et une **connexion** : chaque responsable ne voit que son magasin.
- **Base de données** : rien n'est perdu au redémarrage, et l'historique des validations sert d'audit.
- **L'agent travaille en arrière-plan** (file SQS) : l'interface ne bloque jamais.
- **Règles réglables** par magasin depuis le tableau de bord.
- **Import d'un catalogue CSV** (colonnes `produit, stock, seuil_min, prix_vente, fournisseur, prix_achat`).
- **Expiration automatique** des demandes sans réponse.
- **Rapport PDF** envoyé chaque soir au validateur.

## Lancer sur son PC (sans AWS)

Il faut [Docker Desktop](https://www.docker.com/products/docker-desktop/).

```bash
cp .env.exemple .env        # puis remplir API_KEY (ou mettre MOCK=1)
docker compose up --build
```

Ouvrir http://localhost:8080. Chaque service local imite un service AWS : PostgreSQL pour RDS, ElasticMQ pour SQS, nginx pour CloudFront, et un petit programme pour les Lambda. Avec `EMAIL_MODE=console`, les emails s'affichent dans les logs (`docker compose logs -f lambdas`).

Rapport du soir à la demande : `docker compose exec lambdas python local/lambdas_locales.py rapport`

## Déployer sur AWS

Voir **[DEPLOIEMENT.md](DEPLOIEMENT.md)**, étape par étape (environ 45 minutes la première fois).

## Tests

```bash
pip install -r backend/requirements-dev.txt
python -m pytest backend/tests -q      # gardien, API, worker, files SQS (base PostgreSQL de test)
python -m pytest lambdas/tests -q      # les 4 Lambda (faux AWS avec moto)
```

## Organisation du dépôt

| Dossier | Contenu |
| --- | --- |
| `backend/` | `gardien.py` (règles), `agent.py` (Gemma 4), `worker.py`, `api.py`, `auth.py` (Cognito), `donnees.py`, `db.py`, `schema.sql`, `Dockerfile` |
| `lambdas/` | Une fonction par dossier, `commun/outils.py`, `build.py` (paquets .zip) |
| `frontend/` | `index.html` (tableau de bord), `telephone.html` (page du QR code), `auth.js`, `config.js` |
| `infra/terraform/` | Toute l'infrastructure AWS |
| `local/` | Configuration de l'environnement local (nginx, ElasticMQ, Lambda locales) |
| `.github/workflows/` | CI/CD |

## Le modèle

**Gemma 4** (`gemma-4-26b-a4b-it`, Google, open-weight) appelé par l'adresse compatible OpenAI de l'API Gemini. Licence : [Gemma Terms of Use](https://ai.google.dev/gemma/terms). N'importe quel serveur compatible OpenAI (Ollama…) fonctionne en changeant `BASE_URL`.

## Équipe

Ines BOUALI · Nouha BOUTI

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

> **Version finale (mini-projet DevOps & Cloud AWS, Pr Belguidoum)** : Kubernetes (Minikube puis Amazon EKS),
> Jenkins, Terraform, Prometheus + Grafana, journal d'audit DynamoDB et chaîne CloudWatch → SNS → Lambda.
>
> - **Tout lancer et tester en une commande** : `.\scripts\tout-tester.ps1` (Windows) ou `bash scripts/tout-tester-mac.sh` (Mac)
> - Tout tester en local, pas à pas : **[GUIDE-LOCAL.md](GUIDE-LOCAL.md)** (Windows) ou **[GUIDE-MAC.md](GUIDE-MAC.md)** (Mac, en 3 commandes)
> - Déployer sur AWS (Learner Lab) : **[DEPLOIEMENT.md](DEPLOIEMENT.md)** (schéma de l'architecture inclus)
> - Ce qui a changé depuis la version 6, et pourquoi : **[CHANGEMENTS.md](CHANGEMENTS.md)**

| Outil | Rôle dans Gardien |
| --- | --- |
| **Docker** | Images `gardien-backend` (api + worker) et `gardien-web` (nginx + pages) |
| **Kubernetes** (Kustomize) | `k8s/base` + overlays `local` (Minikube) et `aws` (EKS) : sondes, HPA, rolling update |
| **Jenkins** | `Jenkinsfile` : tests → images → scan Trivy → ECR → EKS, retour arrière automatique |
| **Terraform** | `infra/terraform` en 2 couches : **socle** gardé (VPC, ECR, SQS, DynamoDB, S3, Lambda, SNS, alertes budget) et **session** détruite après chaque essai (EKS, nœuds, Jenkins) ; état dans S3 + verrou |
| **Prometheus + Grafana** | Métriques de l'api et du worker, 3 règles d'alerte |
| **LocalStack** | Le « faux AWS » du PC : DynamoDB, S3, SNS, Lambda, et Terraform testé à 0 $ |
| **AWS** | EKS, EC2, ECR, EBS, ELB, SQS, DynamoDB, S3, Lambda, EventBridge, SNS, CloudWatch — avec **LabRole** seulement |

## Lancer sur son PC (sans AWS)

Il faut [Docker Desktop](https://www.docker.com/products/docker-desktop/).

```powershell
Copy-Item .env.exemple .env        # puis remplir API_KEY (ou mettre MOCK=1)
docker compose up --build -d
.\scripts\tester-local.ps1 -AvecIncident
```

Ouvrir http://localhost:8080. Tout le reste (Terraform sur LocalStack, Jenkins, Minikube, Grafana) :
**[GUIDE-LOCAL.md](GUIDE-LOCAL.md)** (Windows) et **[GUIDE-MAC.md](GUIDE-MAC.md)** (Mac).

## Sur AWS (Learner Lab, 50 $)

```bash
bash scripts/aws-demarrer.sh      # crée la partie payante (EKS + Jenkins) ; Jenkins déploie Gardien, ≈ 45 min
bash scripts/aws-arreter.sh       # à la fin de CHAQUE essai : la détruit, garde le socle gratuit
```

Un email est envoyé à chaque tranche de 5 $ consommés. Détails : **[DEPLOIEMENT.md](DEPLOIEMENT.md)**.

## Tests

```powershell
pip install -r backend/requirements-dev.txt
python -m pytest backend/tests -q      # gardien, API, worker, audit, métriques (base PostgreSQL de test)
python -m pytest lambdas/tests -q      # les 6 Lambda (faux AWS avec moto)
```

## Organisation du dépôt

| Dossier | Contenu |
| --- | --- |
| `backend/` | `gardien.py` (règles), `agent.py` (Gemma 4), `worker.py`, `api.py`, `audit.py` (DynamoDB), `metriques.py` (Prometheus), `db.py`, `schema.sql`, `Dockerfile` |
| `frontend/` | `index.html`, `telephone.html` (page du QR code), `nginx.conf`, `Dockerfile` |
| `lambdas/` | Une fonction par dossier (notifications, import_catalogue, expiration, rapport, incident), `commun/outils.py`, `build.py` |
| `k8s/` | `base/`, `overlays/local`, `overlays/aws` (application), `overlays/aws-plateforme` (namespace, StorageClass, droits de Jenkins), `monitoring/` |
| `infra/terraform/` | `modules/services/`, `local/` (LocalStack), `socle/` (AWS, gardé), `session/` (AWS, EKS + Jenkins, détruit après chaque essai) |
| `ci/` | Image de tests, image et compose de Jenkins |
| `local/` | LocalStack (`init.sh`), ElasticMQ, Lambda locales |
| `scripts/` | Local : `tout-tester.ps1` / `tout-tester-mac.sh`. AWS : `aws-demarrer.sh`, `aws-arreter.sh`, `aws-etat.sh`, `cleanup.sh` |
| `Jenkinsfile` | Le pipeline CI/CD |

## Le modèle

**Gemma 4** (`gemma-4-26b-a4b-it`, Google, open-weight) appelé par l'adresse compatible OpenAI de l'API Gemini. Licence : [Gemma Terms of Use](https://ai.google.dev/gemma/terms). N'importe quel serveur compatible OpenAI (Ollama…) fonctionne en changeant `BASE_URL`.

## Équipe

Ines BOUALI · Nouha BOUTI

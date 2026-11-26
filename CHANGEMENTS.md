# Gardien v7 : ce qui change pour le mini-projet DevOps (ShopOps)

La version 6 tournait sur une machine EC2 avec Docker Compose, derrière CloudFront.
Le mini-projet demande autre chose : **Kubernetes (Amazon EKS)**, **Jenkins**, **Prometheus et Grafana**,
une **table DynamoDB branchée à l'application** et une **chaîne CloudWatch → SNS → Lambda → DynamoDB + S3**.

Le code de l'application était déjà bien préparé : la base PostgreSQL garde toutes les données,
et la file SQS sépare l'API du worker. On peut donc lancer plusieurs copies de chaque pod (HPA)
sans rien perdre. Les changements de l'étape 1 sont ciblés.

## 1. Changements dans le code (étape 1, faits)

| # | Changement | Fichiers | Pourquoi (critère de l'énoncé) |
| --- | --- | --- | --- |
| 1 | Métriques Prometheus : `/api/metrics` (API) et `:9100/metrics` (worker) | `backend/metriques.py`, `api.py`, `worker.py` | Critère 4 : Prometheus doit avoir des métriques à lire, Grafana les affiche |
| 2 | Sonde liveness `/api/vivant`, sans la base | `api.py` | Critère 3 : sondes liveness et readiness |
| 3 | Journal d'audit dans DynamoDB + route `/api/audit` | `backend/audit.py`, `api.py`, `worker.py` | Critère 5 : « table DynamoDB connectée à l'app » |
| 4 | Lambda `incident` : SNS → DynamoDB `gardien-incidents` + rapport JSON dans S3 | `lambdas/incident/handler.py`, `build.py` | Critère 5 et étape 6 : remédiation serverless |
| 5 | LocalStack dans `docker-compose.yml` + script qui crée tables, bucket, topic et Lambda | `docker-compose.yml`, `local/localstack/init.sh` | Tester toute la partie AWS sur le PC, à 0 $ |
| 6 | `/api/metrics` bloquée depuis l'extérieur par nginx | `local/nginx.conf` | Critère 6 : ports et accès restreints |
| 7 | Région par défaut `us-east-1` | `auth.py`, `docker-compose.yml`, tests | Le Learner Lab n'autorise que cette région |
| 8 | Arrêt propre et métriques démarrées avant la base | `worker.py` | Rolling update et HPA : Kubernetes envoie SIGTERM avant d'arrêter un pod |
| 9 | `.gitattributes` (fins de ligne LF pour les `.sh`) | `.gitattributes` | Sous Windows, Git convertit en CRLF et le script casse dans le conteneur Linux |
| 10 | Nouveaux tests | `backend/tests/test_api.py`, `lambdas/tests/test_lambdas.py` | Jenkins lancera ces tests à chaque `git push` |

### 1.1 Les métriques Prometheus

| Métrique | Où | Ce qu'elle mesure |
| --- | --- | --- |
| `gardien_decisions_total{decision}` | worker | Actions autorisées, en pause, bloquées par le gardien |
| `gardien_validations_total{choix}` | API | Réponses : `approve`, `reject`, `expire` |
| `gardien_delai_validation_secondes` | API | Temps de réponse du manager (histogramme) |
| `gardien_missions_total{resultat}` | worker | Missions `terminee`, `erreur_agent`, `echec` |
| `gardien_mission_duree_secondes` | worker | Durée d'une mission |
| `gardien_worker_dernier_tour_timestamp` | worker | Si cette heure n'avance plus, le worker est bloqué (règle d'alerte possible) |
| `gardien_http_requetes_total{methode,route,code}` | API | Trafic et erreurs de l'API |
| `gardien_http_duree_secondes{route}` | API | Temps de réponse de l'API |

Les étiquettes utilisent le **modèle** de la route (`/api/demande`), jamais l'adresse réelle :
le jeton secret du QR code n'apparaît donc jamais dans les métriques.

Le worker n'a pas d'API web : il ouvre un petit serveur sur le port 9100 qui sert à la fois
pour Prometheus et pour la sonde liveness de Kubernetes.

### 1.2 Pourquoi deux sondes différentes

| Sonde | Route | Si elle échoue, Kubernetes... |
| --- | --- | --- |
| **liveness** | `/api/vivant` (ne touche pas à la base) | redémarre le pod |
| **readiness** | `/api/sante` (vérifie la base) | arrête de lui envoyer du trafic, sans le redémarrer |

Si la liveness vérifiait la base, une simple coupure de PostgreSQL ferait redémarrer en boucle
tous les pods de l'API, ce qui aggraverait la panne.

### 1.3 Pourquoi DynamoDB en plus de PostgreSQL

PostgreSQL garde ce que l'application **modifie** : stock, règles, journal affiché.
DynamoDB garde une **piste d'audit** qu'on ne fait qu'**ajouter** puis relire par magasin,
du plus récent au plus ancien. C'est exactement une requête `Query` sur une clé de partition :

| Attribut | Rôle |
| --- | --- |
| `magasin` | clé de partition : chaque magasin a ses lignes |
| `horodatage` | clé de tri : date + identifiant, pour lire du plus récent au plus ancien |
| `type` | `decision_gardien`, `decision_manager` ou `expiration` |
| `expire_le` | suppression automatique après 90 jours (TTL) |

Une panne de DynamoDB ne bloque jamais Gardien : l'erreur est écrite dans les logs et la mission continue.
Le jeton secret du QR code n'est jamais archivé.

### 1.4 La Lambda « incident »

```
alarme CloudWatch (CPU des nœuds > 75 %) → SNS gardien-alertes → Lambda gardien-incident
                                                                    ├→ DynamoDB gardien-incidents
                                                                    └→ S3 gardien-rapports/incidents/AAAA/MM/JJ/<id>.json
```

Elle accepte aussi un simple texte publié à la main sur SNS, pour tester sans attendre une vraie alarme.

## 2. Tester sur le PC

```powershell
docker rm -f localstack                 # l'ancien conteneur lancé à la main (il prend le port 4566)
docker compose up --build -d
docker compose logs -f localstack       # attendre « [init] Prêt »
```

| Test | Commande ou adresse | Résultat attendu |
| --- | --- | --- |
| Application | http://localhost:8080, bouton « Gros montant » | Page rouge, puis validation |
| Métriques de l'API | http://localhost:8000/api/metrics | Lignes `gardien_...` |
| Métriques du worker | http://localhost:9100/metrics | `gardien_decisions_total` |
| Métriques bloquées depuis le site | http://localhost:8080/api/metrics | Erreur 404 |
| Audit DynamoDB | `aws --profile localstack dynamodb scan --table-name gardien-audit` | Les décisions de la mission |
| Chaîne d'incident | `aws --profile localstack sns publish --topic-arn arn:aws:sns:us-east-1:000000000000:gardien-alertes --message "CPU 92 %"` | — |
| Incident écrit | `aws --profile localstack dynamodb scan --table-name gardien-incidents` | Une ligne |
| Rapport dans S3 | `aws --profile localstack s3 ls s3://gardien-rapports --recursive` | Un fichier `.json` |

La première fois, LocalStack télécharge l'image d'exécution des Lambda Python : le premier
`sns publish` peut mettre une minute avant que l'incident apparaisse.

Tests automatiques (PostgreSQL du docker-compose, publié sur le port 5433 du PC) :

```powershell
docker compose up -d postgres
docker compose exec postgres createdb -U gardien gardien_test
python -m pip install -r backend/requirements-dev.txt
$env:TEST_DATABASE_URL = "host=127.0.0.1 port=5433 dbname=gardien_test user=gardien password=gardien"
python -m pytest backend/tests -q
python -m pytest lambdas/tests -q
```

## 3. Ce qui changera aux étapes suivantes (infrastructure)

| Version 6 | Version 7 (mini-projet) | Pourquoi |
| --- | --- | --- |
| EC2 + Docker Compose | Pods dans **Amazon EKS** (Minikube en local) | Exigé par l'énoncé |
| RDS PostgreSQL | PostgreSQL **dans un pod**, disque EBS gp3 | Énoncé : bases en pods pour économiser RDS |
| S3 + CloudFront pour les pages | Pod **nginx** + Service **LoadBalancer** | Énoncé : Service LoadBalancer sur le front |
| GitHub Actions | **Jenkins** sur EC2 (Jenkinsfile) | Exigé par l'énoncé |
| Secrets Manager | **Secret Kubernetes**, créé depuis `.env` (jamais dans Git) | Plus simple dans le cluster, zéro clé dans Git |
| Cognito | Mode `dev` par défaut (Cognito reste possible) | Non demandé ; souvent restreint dans le Learner Lab |
| Rôles IAM créés par Terraform | **LabRole** partout | Le Learner Lab interdit de créer des rôles |
| Métriques tirées des logs CloudWatch | **Prometheus + Grafana**, et alarme CloudWatch sur le CPU des nœuds | Critère 4 + comparaison CloudWatch |
| SQS, 4 Lambda, EventBridge, S3 fichiers | **Gardés** | Fonctionnent avec LabRole et coûtent presque rien |
| SES | `EMAIL_MODE=console` ou `smtp` | SES est souvent indisponible dans le Learner Lab |

Le dossier `infra/terraform` et `.github/workflows` de la version 6 sont encore là : ils seront
remplacés aux étapes Terraform et Jenkins.

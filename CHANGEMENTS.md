# Gardien (version finale) : ce qui change pour le mini-projet DevOps (ShopOps)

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
| 6 | `/api/metrics` bloquée depuis l'extérieur par nginx | `frontend/nginx.conf` | Critère 6 : ports et accès restreints |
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

## 3. Étape Kubernetes (Minikube)

Nouveaux fichiers :

| Fichier | Rôle |
| --- | --- |
| `frontend/Dockerfile` | Image `gardien-web` : nginx + pages + `nginx.conf` (déplacé depuis `local/`). docker compose construit la même image. |
| `k8s/base/` (8 fichiers) | Namespace, ConfigMap, PostgreSQL (StatefulSet + disque), api, worker, web (LoadBalancer), HPA |
| `k8s/overlays/local/` | Minikube : images locales, ElasticMQ dans le cluster, LocalStack sur le PC, 1 copie par pod, HPA 1 à 3 |
| `k8s/overlays/aws/` | EKS : images ECR, vrais SQS et DynamoDB, disques EBS gp3 (à compléter à l'étape Terraform) |
| `k8s/monitoring/` | Réglages Helm de Prometheus + Grafana, ServiceMonitor (api, worker), 3 règles d'alerte |
| `scripts/deployer-local.ps1` | Construit les images, les charge dans Minikube, crée les secrets depuis `.env`, déploie, attend les pods |
| `scripts/test-charge.ps1` | Envoie du trafic à l'api pour montrer le HPA |

Les secrets ne sont jamais dans Git : `gardien-secrets` est créé depuis `.env`, `gardien-db` (mot de passe
PostgreSQL) et `grafana-admin` sont tirés au hasard par le script.

```powershell
docker compose down                       # libérer la RAM et le port 8080
minikube start --driver=docker
.\scripts\deployer-local.ps1              # ou -Monitoring pour Prometheus + Grafana (Minikube à 6 Go)
kubectl port-forward -n gardien svc/web 8080:80   # dans un 2e terminal, puis http://localhost:8080
```

## 4. Étape Jenkins (CI/CD)

| Fichier | Rôle |
| --- | --- |
| `Jenkinsfile` | Pipeline avec un paramètre **CIBLE** : `local` ou `aws` |
| `ci/Dockerfile.tests` | Image qui lance les 36 tests (backend + Lambda) : Jenkins n'a besoin que de Docker |
| `ci/jenkins/Dockerfile` | **Une seule** image Jenkins (client Docker, AWS CLI, kubectl, plugins), utilisée sur le PC ET sur l'EC2 |
| `ci/jenkins/docker-compose.yml` | Jenkins local sur http://localhost:8090, lit le dépôt monté en `file:///depot` |
| `.dockerignore` | `.env`, `.git`, caches : jamais envoyés dans une image |

Étapes du pipeline :

| Étape | local | aws | Détail |
| --- | --- | --- | --- |
| Code | ✓ | ✓ | Affiche le commit construit |
| Tests | ✓ | ✓ | PostgreSQL jetable sur un réseau Docker privé, rapports JUnit dans Jenkins |
| Construction des images | ✓ | ✓ | `gardien-backend:<n° build>` et `gardien-web:<n° build>` (+ tag `local` pour Minikube) |
| Scan Trivy | ✓ | ✓ | Rapport HIGH + CRITICAL ; **arrêt si faille CRITIQUE corrigeable** |
| Envoi dans ECR | — | ✓ | Connexion par LabRole (aucune clé) |
| Déploiement sur EKS | — | ✓ | `kubectl set image` + `rollout status` ; **`rollout undo` automatique** en cas d'échec |
| Vérification | — | ✓ | `curl http://<LB>/api/sante` |

Les Dockerfile font maintenant `apt-get upgrade` / `apk upgrade` (nginx passe en `stable-alpine`) :
moins de failles connues, donc moins de builds bloqués par Trivy.

## 5. Étape Terraform

L'ancien Terraform (EC2 + RDS + CloudFront + Cognito + GitHub Actions) est **supprimé**. Nouvelle organisation :

| Dossier | Rôle | Où on le teste |
| --- | --- | --- |
| *(scripts/aws-demarrer.sh)* | Bucket S3 versionné (état) + table DynamoDB (verrou) + buckets fichiers/rapports, créés avec l'AWS CLI (le Learner Lab interdit une lecture faite par `aws_s3_bucket`) | AWS (une fois) |
| `infra/terraform/modules/services/` | SQS + DLQ, DynamoDB audit et incidents, S3 fichiers et rapports, **5 Lambda**, EventBridge, SNS, alarmes | **LocalStack** et AWS |
| `infra/terraform/local/` | Appelle le module avec les adresses de LocalStack (noms `gardien-tf-*`) | **LocalStack** |
| `infra/terraform/socle/` | **Gardé** entre les essais (≈ 0,50 $/mois) : VPC (2 sous-réseaux publics, sans NAT), **ECR**, le module services, **surveillance du budget** (Lambda `gardien-budget`, email tous les 5 $) | AWS |
| `infra/terraform/session/` | **Détruit après chaque essai** (≈ 0,22 $/h) : **EKS 1.36** + 2 nœuds t3.medium, modules EKS (ebs-csi, metrics-server…), **EC2 Jenkins** (option, configuré par JCasC), alarme CPU des nœuds | AWS |

Choix importants :

- **LabRole partout** (cluster, nœuds, Lambda) et **LabInstanceProfile** pour Jenkins : zéro clé AWS.
- Nœuds avec **IMDSv2 à 2 sauts** : les pods api et worker reçoivent les droits de LabRole (SQS, DynamoDB, S3) sans clé.
- **`upgrade_policy = STANDARD`** : jamais de support étendu EKS (0,60 $/h au lieu de 0,10 $/h).
- Lambda : `INTERNE_TOKEN` en variable d'environnement (plus de Secrets Manager) ; SES remplacé par `console`/`smtp`.
- Jenkins et les nœuds partagent LabRole : EKS voit Jenkins comme un « nœud ». `k8s/overlays/aws/jenkins-rbac.yaml`
  lui donne **seulement** le droit de changer les images dans le namespace `gardien`.
- L'adresse du Load Balancer n'existe qu'après le déploiement Kubernetes : `aws-demarrer.sh` la donne ensuite au socle (`adresse_lb`).

## 6. Scripts

| Script | Rôle |
| --- | --- |
| `scripts/tester-local.ps1` | Test de bout en bout : sondes, mission complète, audit DynamoDB, chaîne d'incident (`-AvecIncident`) |
| `scripts/terraform-local.ps1` | Build des Lambda, `terraform fmt/validate/apply` sur LocalStack, test de l'alerte ; `-Detruire` |
| `scripts/deployer-local.ps1` | `-SansBuild` reprend maintenant les images construites par Jenkins, et les charge toujours dans Minikube |
| `scripts/nettoyer-local.ps1` | Arrête compose, Jenkins, Minikube ; `-Tout` supprime aussi les volumes |
| `scripts/aws-demarrer.sh` | AWS en une commande : état, Lambda, socle, images ECR (amd64), session EKS, application, Load Balancer |
| `scripts/aws-arreter.sh` | AWS, fin d'essai : Load Balancer et disques créés par Kubernetes, puis `terraform destroy` de la session |
| `scripts/aws-etat.sh` | Budget estimé, ce qui coûte, `--corriger`, `--test-email`, `--jenkins` |
| `scripts/cleanup.sh` | AWS, fin du projet : session + socle (`--tout` : + état), puis vérifie qu'il ne reste rien de payant |

Guides : **[GUIDE-LOCAL.md](GUIDE-LOCAL.md)** (tout en local, phases A à G) et **[DEPLOIEMENT.md](DEPLOIEMENT.md)** (AWS).

## 7. De la version 6 à la version finale

| Version 6 | Version finale | Pourquoi |
| --- | --- | --- |
| EC2 + Docker Compose | Pods dans **Amazon EKS** (Minikube en local) | Exigé par l'énoncé |
| RDS PostgreSQL | PostgreSQL **dans un pod**, disque EBS gp3 | Énoncé : bases en pods pour économiser RDS |
| S3 + CloudFront pour les pages | Pod **nginx** + Service **LoadBalancer** | Énoncé : Service LoadBalancer sur le front |
| GitHub Actions | **Jenkins** (même image sur le PC et sur EC2) | Exigé par l'énoncé |
| Secrets Manager | **Secret Kubernetes**, créé depuis `.env` (jamais dans Git) | Plus simple dans le cluster, zéro clé dans Git |
| Cognito | Mode `dev` par défaut (Cognito reste possible) | Non demandé ; souvent restreint dans le Learner Lab |
| Rôles IAM créés par Terraform | **LabRole** partout | Le Learner Lab interdit de créer des rôles |
| Métriques tirées des logs CloudWatch | **Prometheus + Grafana**, et alarmes CloudWatch (CPU des nœuds, DLQ, Lambda) | Critère 4 + comparaison CloudWatch |
| État Terraform sur le PC | **S3 + verrou DynamoDB** | Travail à deux (binôme) sans écraser l'état |
| SQS, 4 Lambda, EventBridge, S3 fichiers | **Gardés** + Lambda **incident** | Fonctionnent avec LabRole et coûtent presque rien |
| SES | `EMAIL_MODE=console` ou `smtp` | SES est souvent indisponible dans le Learner Lab |

## 8. Déploiement AWS en deux couches + alertes budget

| Avant | Maintenant | Pourquoi |
| --- | --- | --- |
| Un seul dossier `infra/terraform/aws` | **`socle/`** (gardé) + **`session/`** (détruite après chaque essai) | Ne payer EKS, EC2 et Load Balancer que pendant les essais ; garder ECR, données et Lambda |
| Budget AWS Budgets facultatif (souvent refusé dans le Learner Lab) | Lambda **`gardien-budget`** toutes les heures : estimation, **email tous les 5 $** à Nouha et Ines, rappel si une session tourne depuis 4 h | Fonctionne avec LabRole, même sans accès à la facturation |
| Déploiement à la main (10 commandes) | `bash scripts/aws-demarrer.sh` / `aws-arreter.sh` (Mac et Git Bash, `.\scripts\aws.ps1` sous PowerShell) | Une commande, rien à oublier |
| Jenkins : assistant + création du job à la main | **Configuration as Code** : admin + mot de passe aléatoire, job `gardien` déjà créé | Jenkins est recréé à chaque session |
| Images en `latest`/numéro de build | Version = **commit Git** (script) ou `build-commit` (Jenkins), construites en **linux/amd64** | ECR immuable ; Mac Apple Silicon → nœuds x86 |
| Overlay `aws` à remplir à la main | Rempli automatiquement dans `.aws-rendu/` (compte, version, adresse du LB) | Rien à modifier ni à commiter |

Buckets S3 : le Learner Lab interdit `s3:GetBucketObjectLockConfiguration` (règle SCP), que la ressource
Terraform `aws_s3_bucket` lit toujours. Sur AWS, les buckets sont donc créés par le script avec l'AWS CLI
(`creer_buckets = false`) ; sur LocalStack, Terraform les crée comme avant.

Emails de validation : depuis le Learner Lab, la connexion SMTP vers Gmail est coupée (`Connection unexpectedly
closed`). La Lambda notifications essaie le port 587, puis 465, puis envoie par **Amazon SNS** (topic
`gardien-validations`, abonné : `EMAIL_MANAGER`) un email texte avec le lien de validation. `EMAIL_MODE=sns` force SNS.

LabRole est écrit et utilisé dans tous les fichiers concernés (`data "aws_iam_role" "lab"`, `LabInstanceProfile`).

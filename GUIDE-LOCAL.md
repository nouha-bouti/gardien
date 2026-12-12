# Tout tester en local, pas à pas (0 $)

Ce guide fait tourner **toute** la chaîne du mini-projet sur le PC, avant de dépenser le moindre dollar AWS.
Les commandes sont pour **PowerShell** (terminal d'IntelliJ IDEA), lancées depuis `C:\projets\gardien`.

**En une seule commande** : `.\scripts\tout-tester.ps1` enchaîne les phases B à F ci-dessous (avec `-SansJenkins` pour
sauter Jenkins, `-Depuis N` pour reprendre à une étape). Sur Mac : voir [GUIDE-MAC.md](GUIDE-MAC.md). Ce guide détaille
chaque phase, pour comprendre ou dépanner.

| Phase | Ce qu'on prouve | Remplace sur AWS | Durée |
| --- | --- | --- | --- |
| A. Tests automatiques | Le code marche (36 tests) | Étape « Tests » de Jenkins | 5 min |
| B. docker compose | L'application complète + audit DynamoDB + chaîne d'incident | — | 10 min |
| C. Terraform sur LocalStack | Le code Terraform des services est juste | `terraform apply` sur AWS | 10 min |
| D. Jenkins local | Le pipeline : tests, images, scan Trivy | Jenkins sur EC2 | 20 min |
| E. Minikube | Kubernetes : pods, sondes, HPA, rolling update, retour arrière | Amazon EKS | 20 min |
| F. Monitoring | Prometheus, Grafana, règles d'alerte | Le même, sur EKS | 15 min |
| G. Nettoyage | Libérer la RAM | `scripts/cleanup.sh` | 2 min |

Faites les phases **dans l'ordre** et **une à la fois** : Docker Desktop n'a que 7,45 Go de RAM.

---

## 0. Vérifier les outils (une fois)

```powershell
docker version --format "{{.Server.Version}}"
minikube version
kubectl version --client
helm version --short
terraform version
aws --version
python --version
aws --profile localstack sts get-caller-identity   # doit répondre (LocalStack démarré)
```

Le jeton LocalStack est une **variable d'environnement Windows**, jamais dans un fichier du projet :

```powershell
setx LOCALSTACK_AUTH_TOKEN "votre-jeton"     # une seule fois, puis FERMER et rouvrir IntelliJ
```

Si un outil manque : `winget install Hashicorp.Terraform`, `winget install Helm.Helm`, `winget install Kubernetes.minikube`.

Les scripts `.ps1` téléchargés sont bloqués par Windows. Une fois :

```powershell
Get-ChildItem scripts\*.ps1 | Unblock-File
```

---

## A. Tests automatiques

```powershell
python -m venv .venv                       # une seule fois
.\.venv\Scripts\Activate.ps1
python -m pip install -r backend/requirements-dev.txt

docker compose up -d postgres
docker compose exec postgres createdb -U gardien gardien_test   # une seule fois (« already exists » = OK)
$env:TEST_DATABASE_URL = "host=127.0.0.1 port=5433 dbname=gardien_test user=gardien password=gardien"
python -m pytest backend/tests -q          # attendu : 28 passed
python -m pytest lambdas/tests -q          # attendu : 8 passed
```

---

## B. L'application complète avec docker compose

```powershell
docker rm -f localstack 2>$null           # ancien conteneur lancé à la main (il prend le port 4566)
docker compose up --build -d
docker compose logs -f localstack         # attendre « [init] Prêt », puis Ctrl+C
docker compose ps                         # 7 conteneurs « running » ou « healthy »
```

Test automatique de bout en bout :

```powershell
.\scripts\tester-local.ps1 -AvecIncident
```

Attendu : des lignes **OK** puis `TOUT EST BON`. Le script vérifie les sondes, lance une mission complète
(SQS → worker → gardien), lit le journal d'audit dans DynamoDB et déclenche la chaîne
SNS → Lambda incident → DynamoDB + S3.

À la main (pour la vidéo) :

| Quoi | Où | Attendu |
| --- | --- | --- |
| Tableau de bord | http://localhost:8080, bouton « Gros montant » | Action en pause, email dans `docker compose logs lambdas` |
| Validation QR | lien `telephone.html?jeton=...` des logs | « Action acceptée » |
| Métriques API | http://localhost:8000/api/metrics | Lignes `gardien_...` |
| Métriques worker | http://localhost:9100/metrics | `gardien_decisions_total` |
| Métriques cachées au public | http://localhost:8080/api/metrics | 404 |
| Audit | `aws --profile localstack dynamodb scan --table-name gardien-audit --max-items 5` | Décisions récentes |

**Garder LocalStack allumé** pour les phases C et E. Arrêter le reste avant la phase D :

```powershell
docker compose stop api worker web lambdas elasticmq postgres
```

---

## C. Terraform contre LocalStack

Le **même module** `infra/terraform/modules/services` que sur AWS crée SQS, DynamoDB, S3, les 5 Lambda,
EventBridge, SNS et les alarmes, mais dans LocalStack. Les noms commencent par `gardien-tf-`.

```powershell
.\scripts\terraform-local.ps1
```

Le script : construit les `.zip` des Lambda, `terraform init`, `fmt`, `validate`, `apply`, puis publie une
alerte sur SNS et vérifie que l'incident arrive dans `gardien-tf-incidents`.
Attendu à la fin : `OK  1 incident(s)` et la liste des ressources (`terraform state list`, ≈ 40 lignes).

Comprendre ce qui a été créé :

```powershell
terraform -chdir=infra/terraform/local output
aws --profile localstack lambda list-functions --query "Functions[].FunctionName"
aws --profile localstack sqs list-queues
```

Supprimer : `.\scripts\terraform-local.ps1 -Detruire`

> Les couches **socle** (VPC, ECR, budget) et **session** (EKS, nœuds, Jenkins) ne peuvent pas tourner sur
> LocalStack (EKS demande le plan payant). On les vérifie avec `terraform validate` :
> `terraform -chdir=infra/terraform/session init -backend=false` puis `terraform -chdir=infra/terraform/session validate`
> (pareil avec `socle`). Le vrai déploiement : [DEPLOIEMENT.md](DEPLOIEMENT.md).

---

## D. Jenkins local

Jenkins tourne dans un conteneur et utilise le Docker de Docker Desktop. **Il lit les commits** :
faites `git commit` avant de lancer un build.

```powershell
docker rm -f my-jenkins jenkins-docker 2>$null      # anciens conteneurs du TP précédent
docker compose -f ci/jenkins/docker-compose.yml up -d --build    # 3 à 5 min la 1re fois
docker exec gardien-jenkins cat /var/jenkins_home/secrets/initialAdminPassword
```

1. Ouvrir http://localhost:8090, coller le mot de passe, **Install suggested plugins**, créer votre compte.
2. **New Item** → nom `gardien` → **Pipeline** → OK.
3. Section *Pipeline* : **Pipeline script from SCM** → **Git** → Repository URL : `file:///depot`
   → Branch : `*/main` (votre branche : `git branch --show-current`) → Script Path : `Jenkinsfile` → **Save**.
4. **Build Now** (CIBLE = auto, c'est-à-dire local sur le PC). Les suivants : **Build with Parameters**, ou rien :
   après ce premier build, Jenkins vérifie Git toutes les 2 minutes et relance le pipeline à chaque nouveau commit.

Attendu dans *Stage View* : `Code` → `Tests` (36 tests, onglet *Test Result*) → `Construction des images`
→ `Scan de sécurité (Trivy)` en vert. Les étapes ECR / EKS / Vérification sont grisées (seulement si CIBLE = aws).

Si Trivy trouve une faille **CRITIQUE corrigeable**, le build s'arrête : c'est voulu (porte de sécurité).
Relancer le build reconstruit les images avec les derniers correctifs (`--pull`). Pour la démo seulement,
on peut décocher `BLOQUER_SI_FAILLE`.

Les images `gardien-backend:local` et `gardien-web:local` sont maintenant dans Docker Desktop
(`docker images gardien-*`). Arrêter Jenkins pour libérer la RAM :

```powershell
docker compose -f ci/jenkins/docker-compose.yml stop
```

---

## E. Kubernetes avec Minikube

```powershell
minikube start --driver=docker --cpus=2 --memory=4096 --kubernetes-version=v1.35.0
.\scripts\deployer-local.ps1 -SansBuild     # images de Jenkins ; sans -SansBuild : le script les construit
```

Le script charge les images dans Minikube, crée les secrets depuis `.env`, applique `k8s/overlays/local`
et attend que tous les pods soient prêts.

Dans un **2e terminal** (le laisser ouvert) :

```powershell
kubectl port-forward -n gardien svc/web 8080:80
```

Puis dans le 1er : `.\scripts\tester-local.ps1` → `TOUT EST BON`.

Démonstrations Kubernetes (pour la vidéo) :

| Démo | Commandes | Ce qu'on voit |
| --- | --- | --- |
| Pods et services | `kubectl get pods,svc,hpa -n gardien -o wide` | postgres, elasticmq, api, worker, web |
| Sondes | `kubectl describe pod -n gardien -l app=api` | Liveness `/api/vivant`, Readiness `/api/sante` |
| Auto-réparation | `kubectl delete pod -n gardien -l app=api` puis `kubectl get pods -n gardien -w` | Un nouveau pod remplace l'ancien |
| HPA | `.\scripts\test-charge.ps1` puis `kubectl get hpa -n gardien -w` | CPU monte, 1 → 2 → 3 copies ; `.\scripts\test-charge.ps1 -Arreter` |
| Rolling update | `kubectl rollout restart deployment/api -n gardien` puis `kubectl rollout status deployment/api -n gardien` | Remplacement sans coupure |
| Retour arrière | `kubectl rollout history deployment/api -n gardien` puis `kubectl rollout undo deployment/api -n gardien` | Retour à la révision précédente |
| Données gardées | `kubectl delete pod postgres-0 -n gardien`, puis recharger le site | L'historique est toujours là (disque PVC) |


---

## F. Prometheus et Grafana

Il faut 6 Go pour Minikube : arrêter tout le reste sauf LocalStack.

```powershell
minikube delete
minikube start --driver=docker --cpus=2 --memory=4096 --kubernetes-version=v1.35.0
.\scripts\deployer-local.ps1 -SansBuild -Monitoring     # 5 à 10 min
```

Le script affiche à la fin les commandes `port-forward` et le **mot de passe Grafana** (tiré au hasard).

| Quoi | Où | Attendu |
| --- | --- | --- |
| Cibles Prometheus | http://localhost:9090/targets | `gardien-api` et `gardien-worker` **UP** |
| Requête | `sum by (decision) (gardien_decisions_total)` dans Prometheus | Compteurs par décision |
| Règles d'alerte | http://localhost:9090/alerts | GardienPodEnCrashLoop, GardienWorkerBloque, GardienTropDeBlocages |
| Grafana | http://localhost:3000 → Dashboards | « Kubernetes / Compute Resources / Namespace (Pods) », namespace gardien |

Lancez une mission depuis le site pendant que Grafana est ouvert : les courbes bougent.

---

## G. Nettoyage

```powershell
.\scripts\nettoyer-local.ps1          # arrête tout (garde les données)
.\scripts\nettoyer-local.ps1 -Tout    # supprime aussi volumes, Terraform LocalStack et le cluster Minikube
```

---

## Dépannage

| Problème | Cause probable | Solution |
| --- | --- | --- |
| `port is already allocated` (8080, 4566, 5433) | Un ancien conteneur | `docker ps -a`, puis `docker rm -f <nom>` |
| `/api/audit` : 503 ou audit vide | LocalStack arrêté ou pas encore prêt | `docker compose up -d localstack`, attendre `[init] Prêt` |
| Pod en `ImagePullBackOff` dans Minikube | Image pas chargée | Relancer `.\scripts\deployer-local.ps1` (sans `-SansBuild`) |
| Pod en `CrashLoopBackOff` | Variable manquante dans `.env` | `kubectl logs -n gardien <pod> --previous` |
| HPA affiche `<unknown>` | metrics-server démarre | Attendre 1-2 min (`minikube addons enable metrics-server`) |
| Jenkins : `permission denied ... docker.sock` | Conteneur pas lancé en root | Utiliser `ci/jenkins/docker-compose.yml` tel quel |
| Jenkins ne voit pas le dernier changement | Pas commité | `git add -A ; git commit -m "..."` |
| Terraform : `ResourceAlreadyExists` | Ressources d'un ancien essai | `.\scripts\terraform-local.ps1 -Detruire`, ou redémarrer LocalStack |
| `bad interpreter: /bin/bash^M` | Fins de ligne Windows | `git add --renormalize . ; git commit`, puis reconstruire |
| Script `.ps1` refusé | Fichier téléchargé | `Unblock-File .\scripts\*.ps1` |

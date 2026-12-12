# Tester Gardien en local sur Mac

Version Mac de [GUIDE-LOCAL.md](GUIDE-LOCAL.md) (écrit pour Windows). Les scripts `.sh` font la même chose
que les scripts `.ps1` d'Ines. **On ne modifie rien et on ne pousse rien** : on récupère la version finale, on teste.

## Une seule commande

```bash
cd ~/projets/gardien            # ton dossier du projet
git pull                        # la version finale
bash scripts/tout-tester-mac.sh # TOUT : préparation du Mac (1re fois), puis les 5 étapes
```

La première fois, `tout-tester-mac.sh` lance tout seul `scripts/preparer-mac.sh` (outils Homebrew, Docker,
`.venv`, profil `localstack`, `.env`).

`tout-tester-mac.sh` enchaîne les 5 étapes qu'Ines a validées sur Windows. Il s'arrête à la première erreur
et te dit comment reprendre (`--depuis N`). Le seul moment où il faut cliquer : la création du job Jenkins
(étape 3), le script t'explique quoi faire et attend.

| Étape | Ce qui est testé | Attendu |
| --- | --- | --- |
| 1 | Application + LocalStack (docker compose), `tester-local.sh` | Mission jugée, audit DynamoDB, incident |
| 2 | Terraform contre LocalStack | `OK 1 incident(s) dans gardien-tf-incidents`, ~38 ressources |
| 3 | Jenkins local (http://localhost:8090) | Code → Tests → Images → Trivy en vert |
| 4 | Gardien dans Minikube (Kubernetes v1.35.0) | Pods `1/1 Running`, `tester-local.sh` OK |
| 5 | Prometheus + Grafana | Cibles `gardien-api` et `gardien-worker` UP, pages ouvertes |

Une étape seule : `bash scripts/tout-tester-mac.sh --seulement 4`.

## Avant de commencer

- **Docker Desktop** lancé, avec **8 Go de mémoire** ou plus (Settings → Resources).
- Mac **Apple Silicon** : Settings → General → **Use Rosetta for x86_64/amd64 emulation** (Lambda de LocalStack).
- **Jeton LocalStack** dans le shell, jamais dans `.env` :
  `echo 'export LOCALSTACK_AUTH_TOKEN="ton-jeton"' >> ~/.zshrc && source ~/.zshrc`
- `.env` : `API_KEY` sans guillemets, `MOCK=1` sans clé Gemini (le script de préparation le crée s'il manque).

## Les scripts Mac

| Script | Rôle |
| --- | --- |
| `scripts/preparer-mac.sh` | Une fois : `brew install` des outils, Docker, `.venv`, profil AWS CLI `localstack`, `.env` |
| `scripts/tout-tester-mac.sh` | Les 5 étapes à la suite (`--depuis N`, `--seulement N`) |
| `scripts/tester-local.sh` | Test de bout en bout (écrit par Nouha) |
| `scripts/terraform-local.sh` | Terraform sur LocalStack (`--detruire` pour supprimer) |
| `scripts/deployer-local.sh` | Déploie dans Minikube (`--sans-build`, `--monitoring`) |
| `scripts/demarrer.sh` | Rallume tout après un redémarrage et ouvre les pages (`--jenkins`, `--arreter`) |
| `scripts/nettoyer-local.sh` | Arrête tout (`--tout` supprime aussi volumes et cluster) |
| `scripts/aws-demarrer.sh` | AWS : crée la session (EKS) et déploie Gardien — voir plus bas |
| `scripts/aws-arreter.sh` | AWS : détruit la session payante, garde le socle gratuit |
| `scripts/aws-etat.sh` | AWS : budget estimé, ce qui coûte, mot de passe Jenkins |
| `scripts/cleanup.sh` | AWS, fin du projet : supprime tout |

## Pour montrer le résultat (vidéo, rapport)

```bash
bash scripts/demarrer.sh            # ou --jenkins pour ajouter Jenkins
```

| Quoi | Où |
| --- | --- |
| Gardien (dans Kubernetes) | http://localhost:8080 |
| Prometheus | http://localhost:9090 (Query : `sum by (decision) (gardien_decisions_total)`) |
| Grafana | http://localhost:3000 → Dashboards → « Kubernetes / Compute Resources / Namespace (Pods) » → `gardien` |
| Tableau de bord Kubernetes | s'ouvre seul ; namespace `gardien` en haut → Workloads |
| AWS local (LocalStack) | https://app.localstack.cloud → LocalStack Instances → Resource Browser |
| Jenkins | http://localhost:8090 |

## Si quelque chose bloque

| Symptôme | Que faire |
| --- | --- |
| `Read timed out`, `no such host`, `network is unreachable` | Connexion : relance (le script réessaie déjà 3 fois) |
| `terraform init` très long | Normal la 1re fois : plugin AWS de 150 Mo |
| Jenkins : « No such plugin » | Choisir « Select plugins to install » → None |
| Jenkins : `permission denied ... docker.sock` | Docker Desktop → Settings → Advanced → Allow the default Docker socket |
| Nœud Minikube `NotReady` | Le script donne l'image kindnet tout seul ; sinon `kubectl describe node minikube` |
| Pods du monitoring en `ImagePullBackOff` | Le script télécharge les images avec Docker et réessaie |
| Grafana `2/3` quelques minutes | Normal : il démarre lentement (réglé dans `k8s/monitoring/values.yaml`) |
| `pip` : `externally-managed-environment` | `source .venv/bin/activate` (ou relancer `preparer-mac.sh`) |
| Une page ne répond plus | `bash scripts/demarrer.sh` |

À la fin : `bash scripts/nettoyer-local.sh`, puis `git status` doit être propre (sinon `git restore .`).

## Sur AWS (Learner Lab) depuis le Mac

Tout est expliqué dans **[DEPLOIEMENT.md](DEPLOIEMENT.md)**. En bref :

```bash
brew install awscli terraform kubectl helm     # une fois (déjà fait par preparer-mac.sh)
# Learner Lab : Start Lab → AWS Details → AWS CLI : Show → coller le bloc dans ~/.aws/credentials
bash scripts/aws-demarrer.sh                   # ≈ 45 min ; Jenkins déploie Gardien, --monitoring pour Grafana
bash scripts/aws-etat.sh                       # budget estimé (email automatique tous les 5 $)
bash scripts/aws-arreter.sh                    # À CHAQUE FIN D'ESSAI, avant End Lab
```

Sur Mac M1/M2/M3, les images sont construites pour x86 (`--platform linux/amd64`) : c'est automatique.

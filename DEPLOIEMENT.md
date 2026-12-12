# Déployer Gardien sur AWS (Learner Lab, 50 $)

À faire **après** avoir réussi les tests locaux ([GUIDE-LOCAL.md](GUIDE-LOCAL.md), [GUIDE-MAC.md](GUIDE-MAC.md)).
Région : `us-east-1` (la seule du Learner Lab). Rôle : **`LabRole` partout** (le Learner Lab interdit de créer
des rôles IAM) ; les EC2 utilisent `LabInstanceProfile`, la clé SSH est `vockey`. Aucune clé AWS dans Git.

En résumé, à chaque essai :

```bash
bash scripts/aws-demarrer.sh      # ≈ 25 min : crée la partie payante et déploie Gardien
# ... tester, faire la démo ...
bash scripts/aws-arreter.sh       # ≈ 10 min : détruit la partie payante (à faire À CHAQUE FOIS)
```

Sur le Mac de Nouha : dans le Terminal. Sur le PC d'Ines : dans **Git Bash**, ou dans PowerShell avec
`.\scripts\aws.ps1 demarrer` / `.\scripts\aws.ps1 arreter` (ce sont les mêmes scripts).

---

## 1. Les deux couches

L'infrastructure Terraform est coupée en deux, pour ne payer que pendant les essais.

| Couche | Dossier | Contenu | Coût | Durée de vie |
| --- | --- | --- | --- | --- |
| **État** | créé par le script (AWS CLI) | bucket S3 versionné de l'état Terraform + table DynamoDB de verrous | ≈ 0 $ | tout le projet |
| **Socle** | `infra/terraform/socle` | VPC + 2 sous-réseaux publics (sans NAT), dépôts **ECR**, files **SQS**, tables **DynamoDB**, buckets **S3**, 5 **Lambda** métier, **EventBridge**, **SNS**, alarme DLQ, **surveillance du budget** | ≈ 0,50 $ par mois | tout le projet |
| **Session** | `infra/terraform/session` | cluster **EKS**, 2 nœuds **t3.medium**, modules EKS (ebs-csi, metrics-server…), alarme CPU, **EC2 Jenkins** + ce que Kubernetes crée : **Load Balancer**, disque **EBS** de PostgreSQL | ≈ 0,27 $/h | créée au début de l'essai, **détruite à la fin** |

> **Buckets S3 créés avec l'AWS CLI.** Le Learner Lab a une règle d'organisation (SCP) qui interdit
> `s3:GetBucketObjectLockConfiguration`. La ressource Terraform `aws_s3_bucket` lit toujours ce réglage et
> échoue (`AccessDenied … explicit deny in a service control policy`). `aws-demarrer.sh` crée donc les 3 buckets
> (état, fichiers, rapports : privés, chiffrés, état versionné, rapports effacés après 90 jours) et la notification
> S3 → Lambda avec l'AWS CLI ; Terraform n'utilise que leurs noms (`creer_buckets = false` dans le socle). Sur
> LocalStack, Terraform les crée lui-même comme avant.

La session lit les sorties du socle (VPC, sous-réseaux, topic SNS) avec `terraform_remote_state` : on peut la
détruire et la recréer autant de fois qu'on veut sans toucher au socle. Les images Docker restent dans ECR :
le deuxième essai ne reconstruit rien si le code n'a pas changé.

```mermaid
flowchart LR
  subgraph SESSION[SESSION - payante, détruite après chaque essai]
    LB[Load Balancer] --> WEB[web x2]
    subgraph EKS[EKS 1.36 - 2 x t3.medium]
      WEB --> API[api x2..5 HPA] --> PG[(postgres EBS gp3)]
      W[worker x2] --> PG
    end
    J[Jenkins EC2 t3.medium<br>option]
  end
  subgraph SOCLE[SOCLE - gratuit ou presque, gardé]
    ECR[(ECR)]
    Q[[SQS missions / notifications]]
    DDB[(DynamoDB audit, incidents)]
    S3[(S3 fichiers, rapports)]
    L[5 Lambda + EventBridge]
    SNS[SNS alertes]
    B[Lambda budget<br>toutes les heures] --> SB[SNS budget] --> MAIL[emails Nouha + Ines]
  end
  API --> Q --> W
  API & W --> DDB
  J -->|images| ECR --> EKS
  B -. compte ce qui tourne .-> SESSION
```

## 2. Choix des instances (selon les besoins de Gardien)

| Où | Choix | Pourquoi |
| --- | --- | --- |
| Nœuds EKS | **2 × t3.medium** (2 vCPU, 4 Go) | Gardien demande ≈ 1 Go (api 2→5 × 160 Mo, worker 2 × 192 Mo, web 2 × 32 Mo, postgres 256 Mo), Prometheus + Grafana ≈ 1,5 Go, système EKS ≈ 0,5 Go. 2 × 4 Go = 8 Go : de la marge pour le HPA. Un t3.medium accepte 17 pods (34 pour 2) ; un **t3.small** n'en accepte que 11 et n'a que 2 Go : trop juste avec le monitoring. Un t3.large coûterait le double pour rien. 2 nœuds = 2 zones : si une zone tombe, Gardien continue. |
| Jenkins | **t3.medium**, disque 30 Go | Jenkins (Java) + `docker build` de 2 images + Trivy : 1,5 à 3 Go de mémoire pendant un build. Un t3.small manquerait de mémoire. 30 Go pour les images et la base Trivy. Créé à chaque session : c'est lui qui déploie l'application. |
| Cluster EKS | version **1.36**, support **STANDARD** | 0,10 $/h. `upgrade_policy STANDARD` évite le support étendu (0,60 $/h). |
| Réseau | sous-réseaux **publics, sans NAT Gateway** | Un NAT coûte 0,045 $/h + données : inutile ici (les nœuds ont une IP publique, sécurité par groupes de sécurité). |
| Disques | **gp3** | moins cher que gp2 à taille égale. |

Les t3 sont « burstables » : au repos ils accumulent des crédits CPU. Un test de charge de 10 minutes ne coûte
rien de plus en pratique.

## 3. Alertes budget : un email tous les 5 $

Le Learner Lab ne donne pas accès à AWS Budgets ni à Cost Explorer. Gardien a donc sa propre surveillance,
dans le **socle** (elle tourne même quand la session est détruite) :

1. La Lambda **`gardien-budget`** est lancée **toutes les heures** par EventBridge.
2. Elle liste ce qui coûte dans le compte (clusters EKS, EC2 en marche, IP publiques, Load Balancers, disques EBS,
   NAT, IP fixes) et applique les prix d'`us-east-1` pour obtenir un **coût par heure**.
3. Elle ajoute ce coût à un total gardé dans DynamoDB (`gardien-budget`).
4. Chaque fois que le total passe un palier de **5 $** (5, 10, 15…), elle envoie un email par SNS à
   **nouha.bouti@univ-constantine2.dz** et **ines.bouali@univ-constantine2.dz** : montant, ce qui tourne,
   heures restantes à ce rythme.
5. **Rappel** : si des ressources payantes tournent depuis **4 h**, un email « Avez-vous oublié d'arrêter
   la session ? » est envoyé (puis toutes les 4 h).

**À faire une fois** (après le premier `aws-demarrer.sh`) :

- Chacune ouvre l'email **« AWS Notification - Subscription Confirmation »** (regarder dans les spams) et clique
  **Confirm subscription**. Sans ce clic, aucune alerte n'arrive.
- Recaler l'estimation sur le chiffre officiel du Learner Lab (en haut de la page du lab : « Used $ … »),
  par exemple s'il affiche 3,20 $ :

  ```bash
  bash scripts/aws-etat.sh --corriger 3.20
  bash scripts/aws-etat.sh --test-email      # vérifie que les emails arrivent
  ```

À tout moment : `bash scripts/aws-etat.sh` affiche l'estimation, le coût actuel par heure et ce qui tourne.

> C'est une **estimation** (± 10 %) : le transfert de données et les petites requêtes ne sont pas comptés. Le
> chiffre officiel reste celui du Learner Lab ; on peut recaler avec `--corriger` quand on veut.
> Adresses ou palier à changer : `infra/terraform/socle/terraform.tfvars` (copier `terraform.tfvars.exemple`).

## 4. Préparer l'ordinateur (une seule fois)

**Mac (Nouha)** :

```bash
brew install awscli terraform kubectl helm       # déjà fait si tu as lancé scripts/preparer-mac.sh
```

Docker Desktop doit être lancé. Sur un Mac M1/M2/M3, les images sont construites pour processeur x86
(`--platform linux/amd64`, les nœuds t3 sont des x86) : c'est automatique, juste un peu plus lent la première fois.

**Windows (Ines)** : AWS CLI (`winget install Amazon.AWSCLI`), Terraform, kubectl, Git (pour Git Bash). Helm est
facultatif (seulement pour `--monitoring`).

Le fichier **`.env`** est le même que pour les tests locaux (clé Gemma, `INTERNE_TOKEN`, emails…). Les scripts
le lisent ; il n'est jamais envoyé sur GitHub ni écrit dans un fichier Terraform.

## 5. À chaque essai

### 5.1 Démarrer le Learner Lab et copier les identifiants

1. AWS Academy → Learner Lab → **Start Lab**, attendre le point **vert**.
2. **AWS Details** → **AWS CLI : Show** → copier tout le bloc `[default]`.
3. Le coller dans `~/.aws/credentials` en **remplaçant** l'ancien (il change à chaque session) :
   - Mac : `nano ~/.aws/credentials` (coller, puis Ctrl+O, Entrée, Ctrl+X)
   - Windows : `notepad $env:USERPROFILE\.aws\credentials`
4. Vérifier : `aws sts get-caller-identity` → un ARN avec `voclabs`.

Ne jamais coller ces identifiants dans le chat, dans Git ou dans une capture d'écran.

### 5.2 Lancer

```bash
cd ~/gardien                       # Windows : cd /c/projets/gardien dans Git Bash
git pull
bash scripts/aws-demarrer.sh       # option : --monitoring (Jenkins est toujours créé et déploie)
```

Le script fait tout, dans l'ordre :

| Étape | Ce qui se passe | Durée |
| --- | --- | --- |
| 1 | vérifie les outils, les identifiants (refuse LocalStack), `.env` | secondes |
| 2 | crée **si absents** le bucket d'état, la table de verrous et les buckets fichiers et rapports (AWS CLI) | 1 min |
| 3 | construit les 6 paquets Lambda si absents | 1 min |
| 4 | `terraform apply` du **socle** (ne change rien s'il existe déjà) ; signale les emails non confirmés | 1 à 3 min |
| 5 | vérifie que la **branche Git en cours est poussée sur GitHub** : c'est elle que Jenkins surveillera (les images ne sont plus construites sur le PC : Docker n'est pas nécessaire) | secondes |
| 6 | `terraform apply` de la **session** : EKS, nœuds, Jenkins | ≈ 15 min |
| 7 | configure kubectl dans `.aws-rendu/kubeconfig` (le contexte Minikube n'est pas touché), attend les nœuds | 1 min |
| 8 | **plateforme** (`k8s/overlays/aws-plateforme` : namespace, StorageClass gp3, droits de Jenkins) + secrets depuis `.env`, puis lance le **premier build Jenkins** et attend que **Jenkins** déploie l'application | 15 à 20 min |
| 9 | attend le **Load Balancer**, met son adresse dans `PUBLIC_URL` (QR codes) et dans les Lambda, teste `/api/sante` | 3 à 5 min |

À la fin : l'adresse du site (ouverte automatiquement), le coût par heure et l'estimation du budget.

En cas d'erreur : le message dit quoi faire, le journal complet est dans `.aws-rendu/`. **Relancer la même
commande** reprend où ça s'est arrêté (Terraform ne recrée pas ce qui existe déjà).

### 5.3 Tester sur AWS

```bash
export KUBECONFIG=$PWD/.aws-rendu/kubeconfig       # kubectl vers EKS dans ce terminal
kubectl get pods -n gardien -o wide                # pods répartis sur les 2 nœuds
```

| Test | Commande | Attendu |
| --- | --- | --- |
| Application | l'adresse `http://…elb.amazonaws.com` | tableau de bord, mission, QR code |
| Audit | `aws dynamodb scan --table-name gardien-audit --max-items 5` | les décisions |
| Chaîne d'incident | `aws sns publish --topic-arn $(terraform -chdir=infra/terraform/socle output -raw topic_alertes) --message "CPU 92 %"` | — |
| Incident | `aws dynamodb scan --table-name gardien-incidents` | une ligne + un rapport dans `s3://gardien-rapports-<compte>` |
| HPA | `bash scripts/test-charge.sh --aws` puis `kubectl get hpa -n gardien -w` | 2 → 5 copies de l'api |
| Vraie alarme | laisser la charge 10 min | alarme `gardien-cpu-noeuds-eleve` → incident |
| Budget | `bash scripts/aws-etat.sh` | ≈ 0,27 $/h pendant la session (EKS + nœuds + Jenkins) |

Arrêter la charge : `bash scripts/test-charge.sh --arreter --aws`.

### 5.4 Arrêter (obligatoire, à chaque fois)

```bash
bash scripts/aws-arreter.sh
```

Supprime d'abord ce que Kubernetes a créé (Load Balancer, disque EBS : Terraform ne les connaît pas), puis
`terraform destroy` de la **session**. Le socle reste. À la fin, le script affiche ce qui pourrait encore coûter :
tout doit être à 0.

Ensuite seulement : **End Lab**.

> **Important** : quand le minuteur du Learner Lab arrive à 0 (ou avec End Lab), AWS arrête les EC2 mais
> **pas le cluster EKS ni le Load Balancer**, qui continuent de coûter ≈ 3 $ par jour. Toujours lancer
> `aws-arreter.sh` avant. Si vous oubliez, l'email de rappel (4 h) vous le dira : Start Lab, copier les
> identifiants, `bash scripts/aws-arreter.sh`.

## 6. Jenkins sur AWS (CI/CD, toujours créé)

```bash
export GITHUB_TOKEN=ghp_...        # seulement si le dépôt GitHub est PRIVÉ (jeton « lecture seule », voir plus bas)
bash scripts/aws-demarrer.sh
bash scripts/aws-etat.sh --jenkins # adresse + mot de passe admin (ne pas faire de capture d'écran)
```

**C'est toujours Jenkins qui teste, construit et déploie l'application**, et il la redéploie tout seul
à chaque push :

| Qui | Fait quoi |
| --- | --- |
| `aws-demarrer.sh` (une fois par session) | infrastructure (Terraform), **plateforme** dans EKS (namespace, StorageClass, droits de Jenkins, Secrets du `.env`), lance le **premier** build Jenkins et attend la fin, puis met l'adresse du Load Balancer dans `PUBLIC_URL` et les Lambda |
| **Jenkins** (premier build, puis **chaque push**) | tests → images → scan Trivy → ECR → **déploiement EKS** (`kubectl apply -k k8s/overlays/aws`) → vérification, retour arrière si échec |

Jenkins démarre **déjà configuré** (Configuration as Code, aucun assistant, aucun clic) :

- utilisateur `admin` avec un mot de passe tiré au hasard par Terraform ;
- le job **`gardien`** existe déjà, branché sur `https://github.com/nouha-bouti/gardien.git`, **branche en cours**
  sur le PC au lancement du script (elle doit être poussée sur GitHub : le script le vérifie) ;
- **lancement automatique** : le `Jenkinsfile` demande à Jenkins de vérifier GitHub toutes les 2 minutes
  (`triggers { pollSCM('H/2 * * * *') }`) ; chaque nouveau commit relance le pipeline, avec `CIBLE = auto` (= `aws`
  sur ce Jenkins). Pas de webhook GitHub : ce Jenkins n'est ouvert qu'à votre IP et change d'adresse à chaque
  session, GitHub ne pourrait pas le joindre ;
- droits AWS par `LabInstanceProfile` (LabRole) : aucune clé dans Jenkins ;
- port 8080 ouvert **seulement pour votre IP** (détectée par le script).

Tester la CI/CD : modifier le code, `git commit`, `git push` → dans les 2 minutes un build démarre tout seul
(« Started by an SCM change ») → 10 à 15 minutes plus tard la nouvelle version est en ligne. Lancer à la main
reste possible : job `gardien` → **Build with Parameters**.

**Jeton GitHub** (dépôt privé seulement) : GitHub → Settings → Developer settings → Fine-grained tokens →
dépôt `gardien`, permission *Contents : Read-only*. Le mettre seulement dans `export GITHUB_TOKEN=…` dans le
terminal : jamais dans un fichier du projet.

## 7. Monitoring sur EKS (option `--monitoring`)

```bash
bash scripts/aws-demarrer.sh --monitoring
export KUBECONFIG=$PWD/.aws-rendu/kubeconfig
kubectl port-forward -n monitoring svc/monitoring-grafana 3001:80          # http://localhost:3001
kubectl get secret grafana-admin -n monitoring -o jsonpath='{.data.admin-password}' | base64 --decode
```

Grafana et Prometheus ne sont pas exposés sur Internet (port-forward seulement). Port 3001 car le 3000 est
souvent pris par un autre projet.

## 8. Fin du projet : tout supprimer

```bash
bash scripts/cleanup.sh            # session + socle (images ECR, données, Lambda, alertes budget)
bash scripts/cleanup.sh --tout     # + le bucket d'état et la table de verrous
```

Le script demande de taper `oui`, puis vérifie qu'il ne reste rien de payant.

## 9. Dépannage

| Problème | Solution |
| --- | --- |
| `pas d'identifiants AWS valides` / `ExpiredToken` | Start Lab, recopier le bloc `[default]` dans `~/.aws/credentials` (il change à chaque session) |
| `AccessDenied … s3:Get… explicit deny in a service control policy` | règle du Learner Lab : ne pas créer de bucket S3 avec Terraform (le script le fait avec l'AWS CLI) |
| `ce sont les identifiants de LocalStack` | `unset AWS_PROFILE` (ou fermer le terminal), puis relancer |
| `Error acquiring the state lock` | une autre commande Terraform tourne (ou a été coupée) : attendre, ou `terraform -chdir=infra/terraform/session force-unlock <ID>` |
| `terraform destroy` échoue (VPC encore utilisé) | relancer `bash scripts/aws-arreter.sh` 2 minutes plus tard (le Load Balancer met du temps à partir) |
| Pods `ImagePullBackOff` | image absente de ECR : relancer le build Jenkins (job `gardien` → Build Now) |
| Pods `Pending` | `kubectl describe pod …` : souvent pas assez de place → ne pas lancer `--monitoring` avec 2 nœuds déjà chargés, ou attendre le HPA |
| Mac M1 : `exec format error` dans un pod | image construite sans `--platform linux/amd64` (le script le fait : ne pas pousser d'image à la main) |
| Email de validation : `Connection unexpectedly closed` dans `aws logs tail /aws/lambda/gardien-notifications` | le réseau du Learner Lab coupe la connexion vers Gmail : la Lambda bascule seule sur **Amazon SNS** (email texte avec le lien de validation). Le validateur (`EMAIL_MANAGER`) doit confirmer l'abonnement « gardien-validations » une fois |
| Pas d'email de budget | confirmer l'abonnement (spams), puis `bash scripts/aws-etat.sh --test-email` |
| Jenkins ne répond pas | attendre 8 min ; votre IP a changé ? relancer `aws-demarrer.sh` (met à jour l'accès) |

## 10. Sécurité : à retenir

- **LabRole** partout : cluster EKS, nœuds, Lambda, EC2 Jenkins (`LabInstanceProfile`). Aucune clé AWS dans
  Git, dans Jenkins ou dans le cluster.
- `.env`, `terraform.tfvars`, `*.tfstate` et `.aws-rendu/` sont ignorés par Git. Les secrets passent à Terraform
  par des variables d'environnement (`TF_VAR_…`), et à Kubernetes par des Secrets créés au lancement.
- L'état Terraform est dans S3 (chiffré, versionné) avec un verrou DynamoDB : Ines et Nouha ne peuvent pas
  lancer `apply` en même temps sur le même compte.
- Jenkins ne peut que créer et mettre à jour les objets de l'application dans le namespace `gardien`
  (`k8s/overlays/aws-plateforme/jenkins-rbac.yaml`) : ni Secrets, ni suppression, ni rien hors du namespace. Son
  port n'est ouvert qu'à votre IP, son mot de passe est aléatoire.
- ECR : versions immuables et scan à l'envoi ; Trivy bloque le pipeline si faille critique corrigeable.
- Grafana et Prometheus ne sont pas exposés.

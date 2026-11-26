# Déployer Gardien sur AWS, étape par étape

Durée : environ 45 minutes la première fois (dont 15 minutes d'attente pendant que AWS crée la base et CloudFront).

## 0. Combien ça coûte

Prix indicatifs pour la région Paris (`eu-west-3`), service allumé 24 h/24. Vérifiez sur [calculator.aws](https://calculator.aws).

| Service | Par mois |
| --- | --- |
| EC2 t3.small + disque 20 Go | ~18 $ |
| RDS db.t4g.micro + 20 Go | ~15 $ |
| Adresse IP publique | ~3,6 $ |
| Secrets Manager (1 secret) | 0,40 $ |
| CloudFront, S3, SQS, Lambda, SES, Cognito, ECR, CloudWatch | ~1 à 2 $ (presque tout dans l'offre gratuite) |
| **Total** | **~38 $** |

**Avec 50 $, il faut donc éteindre quand vous ne travaillez pas** (voir l'étape 9). Allumé seulement 8 h par jour en semaine, le projet coûte environ 15 $ par mois. Pour réduire encore, mettez `instance_type = "t3.micro"` (environ −9 $). Les nouveaux comptes AWS reçoivent aussi des crédits gratuits.

Terraform crée une alerte de budget qui vous écrit à 50 % et à 90 % de `budget_mensuel`.

## 1. Ce qu'il faut installer

- [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html)
- [Terraform](https://developer.hashicorp.com/terraform/install) 1.6 ou plus
- Python 3.12 et Git
- Un compte GitHub (pour le déploiement automatique)

Connectez la CLI à votre compte, avec un utilisateur IAM administrateur et **jamais le compte root** :

```bash
aws configure          # clé d'accès, clé secrète, région eu-west-3
aws sts get-caller-identity
```

## 2. Préparer les secrets

1. Clé Gemini (Gemma 4) : https://aistudio.google.com/apikey
2. Copiez le fichier d'exemple et remplissez-le :

```bash
cd infra/terraform
cp terraform.tfvars.exemple terraform.tfvars
```

`terraform.tfvars` est ignoré par Git. Ne le partagez jamais.

> Le fichier d'état de Terraform (`terraform.tfstate`) contient aussi des secrets. Il reste sur votre PC et il est ignoré par Git.

## 3. Construire les paquets des Lambda

Depuis la racine du projet :

```bash
python lambdas/build.py
```

Cela crée 4 fichiers `.zip` dans `lambdas/build/`.

## 4. Créer l'infrastructure

```bash
cd infra/terraform
terraform init
terraform plan        # lire ce qui va être créé (une centaine de ressources)
terraform apply       # taper yes
```

Comptez 10 à 20 minutes (RDS et CloudFront sont les plus longs). À la fin, Terraform affiche l'adresse du site et les variables pour GitHub.

## 5. Confirmer les emails (important)

Vous allez recevoir plusieurs emails :

| Email | Action |
| --- | --- |
| **Amazon SES** « Email Address Verification Request » (expéditeur et validateur) | Cliquer sur le lien. Sans ça, aucun email de validation ne part. |
| **AWS Notifications** « Subscription Confirmation » | Cliquer sur « Confirm subscription » pour recevoir les alarmes. |
| **Votre accès à Gardien** (Cognito) | Garder le mot de passe provisoire pour la première connexion. |

Tant que votre compte SES est en « sandbox », l'expéditeur **et** le destinataire doivent être vérifiés. C'est suffisant pour le projet.

## 6. Envoyer le code sur GitHub et déployer

1. Créez un dépôt GitHub **privé** (le projet fait partie de votre PFE) et poussez le code :

```bash
git init && git add . && git commit -m "Gardien v6 : architecture AWS"
git branch -M main
git remote add origin https://github.com/VOTRE-COMPTE/gardien.git
git push -u origin main
```

2. Vérifiez que `github_repo` dans `terraform.tfvars` est exactement `VOTRE-COMPTE/gardien`. Si vous l'avez changé, relancez `terraform apply`.

3. Dans GitHub : **Settings → Secrets and variables → Actions → onglet Variables**. Créez chaque variable affichée par :

```bash
terraform output variables_github
```

(`AWS_REGION`, `AWS_ROLE_ARN`, `ECR_REPOSITORY`, `SITE_BUCKET`, `CF_DISTRIBUTION`, `INSTANCE_ID`, `SITE_URL`, `PROJET`). Ce ne sont pas des secrets : GitHub se connecte à AWS par OIDC, sans aucune clé.

4. Onglet **Actions** → « Tests et déploiement » → **Run workflow**. En 5 minutes environ :
   tests → image Docker dans ECR → pages dans S3 → Lambda → redémarrage des conteneurs sur l'EC2 → vérification que le site répond.

Ensuite, chaque `git push` sur `main` redéploie automatiquement.

### Sans GitHub Actions (déploiement à la main)

Il faut Docker sur votre PC :

```bash
ECR=$(terraform -chdir=infra/terraform output -json variables_github | python -c "import sys,json;print(json.load(sys.stdin)['ECR_REPOSITORY'])")
aws ecr get-login-password | docker login --username AWS --password-stdin ${ECR%%/*}
docker build -t $ECR:latest backend && docker push $ECR:latest
aws ssm send-command --instance-ids ID_DE_L_INSTANCE --document-name AWS-RunShellScript \
  --parameters 'commands=["/opt/gardien/deployer.sh"]'
```

## 7. Tester

1. Ouvrez l'adresse `site` donnée par Terraform (https://xxxx.cloudfront.net).
2. Connectez-vous avec votre email et le mot de passe provisoire, puis choisissez votre mot de passe.
3. Cliquez sur « Gros montant » : l'agent travaille, la page rouge s'affiche, l'email avec le QR code arrive.
4. Scannez le QR code avec le téléphone, puis Accepter : l'onglet « Historique des validations » montre la décision.
5. Onglet « Catalogue » → « Importer un catalogue CSV » : le fichier part dans S3, la Lambda l'importe, le résultat apparaît dans le journal.

## 8. Surveiller

- **Tableau de bord CloudWatch** : `terraform output tableau_de_bord_cloudwatch` (décisions du gardien, files SQS, CPU, Lambda, CloudFront).
- **Logs** : CloudWatch → Log groups → `/gardien/api`, `/gardien/worker`, `/aws/lambda/gardien-*`.
- **Terminal sur le serveur**, sans SSH ni port ouvert :

```bash
aws ssm start-session --target ID_DE_L_INSTANCE
sudo docker compose -f /opt/gardien/docker-compose.yml ps
sudo docker compose -f /opt/gardien/docker-compose.yml logs -f worker
```

(Il faut le [plugin Session Manager](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) sur votre PC.)

## 9. Économiser le budget

**Éteindre** quand vous ne travaillez pas :

```bash
aws ec2 stop-instances --instance-ids ID_DE_L_INSTANCE
aws rds stop-db-instance --db-instance-identifier gardien-db
```

**Rallumer** (la base d'abord, attendre environ 5 minutes, puis le serveur) :

```bash
aws rds start-db-instance --db-instance-identifier gardien-db
aws rds wait db-instance-available --db-instance-identifier gardien-db
aws ec2 start-instances --instance-ids ID_DE_L_INSTANCE
```

Une base RDS arrêtée redémarre toute seule après 7 jours : pensez à la rearrêter.

**Tout supprimer** à la fin du projet (plus aucune facture) :

```bash
cd infra/terraform && terraform destroy
```

Et tout recréer avant la soutenance avec `terraform apply` (puis relancer le workflow GitHub).

## 10. Dépannage

| Problème | Solution |
| --- | --- |
| Le site affiche `502` ou `504` | Les conteneurs ne tournent pas encore : lancez le workflow GitHub (étape 6). |
| « Accès direct interdit » | Vous appelez l'EC2 sans passer par CloudFront : utilisez l'adresse cloudfront.net. |
| « … n'est rattaché à aucun magasin » | Ajoutez l'email dans `utilisateurs` de `terraform.tfvars`, puis `terraform apply` et relancez le workflow. |
| L'email de validation n'arrive pas | Vérifiez les deux adresses dans SES (étape 5) et les spams. Le statut de l'email s'affiche sur la page rouge. |
| `Erreur de l'agent` dans le journal | Clé Gemini absente ou invalide : corrigez `gemini_api_key`, `terraform apply`, puis redémarrez (`/opt/gardien/deployer.sh`). Ou mettez `mock = true`. |
| Le workflow échoue à « Connexion à AWS » | `github_repo` doit correspondre exactement au dépôt, et le push doit être sur `main`. |
| `terraform apply` échoue sur un fichier `.zip` | Lancez `python lambdas/build.py` avant. |

## Compte AWS Academy (Learner Lab)

Si votre professeure vous a donné un compte **AWS Academy Learner Lab** (crédit de 50 $), certaines choses sont limitées : il est interdit de créer des rôles IAM, et la session expire toutes les 4 heures. Dans `terraform.tfvars` :

```hcl
region                   = "us-east-1"
role_existant            = "LabRole"
profil_instance_existant = "LabInstanceProfile"
creer_budget             = false
github_repo              = ""
```

- GitHub Actions utilise alors des clés temporaires : copiez `aws_access_key_id`, `aws_secret_access_key` et `aws_session_token` (bouton « AWS Details » du lab) dans les **secrets** GitHub `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` et `AWS_SESSION_TOKEN`, et laissez la variable `AWS_ROLE_ARN` vide. Ces clés changent à chaque session.
- Si Amazon SES n'est pas autorisé dans le lab, mettez `email_mode = "smtp"` et `email_mot_de_passe` (mot de passe d'application Gmail) : les Lambda enverront par Gmail.
- La liste des services autorisés dépend de votre classe : consultez la page « Readme » du lab avant `terraform apply`, et demandez à votre professeure en cas de doute.

## Sécurité : à retenir

- Aucun secret dans Git : `.env`, `terraform.tfvars` et `terraform.tfstate` sont ignorés.
- Les secrets de production sont dans Secrets Manager, lus par les services grâce à leur rôle IAM.
- La base n'est pas joignable depuis Internet ; l'EC2 n'accepte que CloudFront ; il n'y a pas de port SSH.
- Le lien du QR code contient un jeton secret à usage unique.
- **Le mot de passe d'application Gmail utilisé pendant le hackathon a circulé en clair : révoquez-le** sur https://myaccount.google.com/apppasswords et créez-en un nouveau si vous utilisez `email_mode = "smtp"`.

# Déployer Gardien sur AWS (Learner Lab), étape par étape

À faire **seulement après** avoir tout réussi en local ([GUIDE-LOCAL.md](GUIDE-LOCAL.md)).
Région : `us-east-1`. Rôle : `LabRole` partout (le Learner Lab interdit de créer des rôles IAM).

```mermaid
flowchart LR
  U[Navigateur / téléphone] -->|HTTP| LB[Load Balancer]
  subgraph EKS[Amazon EKS - 2 nœuds t3.medium]
    LB --> WEB[web x2<br>nginx]
    WEB --> API[api x2..5<br>HPA]
    API --> PG[(postgres<br>disque EBS gp3)]
    W[worker x2] --> PG
    PROM[Prometheus + Grafana] -.métriques.-> API & W
  end
  API -->|mission| Q1[[SQS missions]] --> W
  W -->|plan| G[Gemma 4]
  W -->|validation| Q2[[SQS notifications]] --> L1[Lambda notifications]
  API & W -->|audit| DDB[(DynamoDB gardien-audit)]
  EB[EventBridge] --> L3[Lambda expiration] & L4[Lambda rapport]
  CW[Alarme CloudWatch<br>CPU nœuds, DLQ] --> SNS[SNS gardien-alertes] --> LI[Lambda incident]
  LI --> DDB2[(DynamoDB incidents)] & S3R[(S3 rapports)]
  J[Jenkins EC2] -->|images| ECR[(ECR)] --> EKS
  J -->|kubectl set image| EKS
```

## 0. Budget

| Ressource | Prix | 3 h de session |
| --- | --- | --- |
| Cluster EKS (support standard) | 0,10 $/h | 0,30 $ |
| 2 nœuds t3.medium | 2 × 0,0416 $/h | 0,25 $ |
| Jenkins t3.medium | 0,0416 $/h | 0,13 $ |
| Load Balancer | ≈ 0,025 $/h | 0,08 $ |
| Disques EBS, ECR, Lambda, SQS, DynamoDB, S3 | quelques centimes | < 0,10 $ |
| **Total** | **≈ 0,25 $/h** | **≈ 0,85 $** |

**End Lab** arrête les EC2 (nœuds et Jenkins) mais **le cluster EKS et le Load Balancer continuent de coûter**.
À la fin de chaque session de travail longue : `bash scripts/cleanup.sh`, puis tout recréer la fois suivante
(Terraform le fait en 20 minutes). Plan conseillé : **session 1** essai complet + cleanup ; **session 2** démo et vidéo + cleanup.

## 1. Avant la session (sur le PC)

```powershell
python lambdas/build.py                       # les 5 .zip des Lambda
Copy-Item infra/terraform/aws/terraform.tfvars.exemple infra/terraform/aws/terraform.tfvars
# remplir terraform.tfvars : interne_token (= celui du .env), acces_jenkins (votre IP/32)
```

## 2. Identifiants du Learner Lab

**Start Lab** → **AWS Details** → **AWS CLI : Show** → copier le bloc dans `%USERPROFILE%\.aws\credentials`
sous `[default]` (il change à chaque session). **Ne jamais le coller ailleurs** (chat, Git, capture).

```powershell
aws sts get-caller-identity          # doit afficher un rôle « voclabs »
```

## 3. Étape 0 : état Terraform (une seule fois par compte)

```powershell
cd infra/terraform/etat
terraform init
terraform apply                      # bucket S3 versionné + table DynamoDB de verrous
terraform output -raw backend_hcl | Out-File -Encoding ascii ..\aws\backend.hcl
cd ..\..\..
```

## 4. Infrastructure (≈ 20 min)

```powershell
terraform -chdir=infra/terraform/aws init -backend-config=backend.hcl
terraform -chdir=infra/terraform/aws plan
terraform -chdir=infra/terraform/aws apply
terraform -chdir=infra/terraform/aws output
```

Crée : VPC (2 sous-réseaux publics, sans NAT), cluster EKS + nœuds + modules (vpc-cni, coredns, kube-proxy,
ebs-csi, metrics-server), 2 dépôts ECR, EC2 Jenkins, et le module `services` (SQS, DynamoDB, S3, 5 Lambda,
EventBridge, SNS, alarmes) — **le même module que celui testé sur LocalStack**.

## 5. kubectl vers EKS

```powershell
aws eks update-kubeconfig --name gardien-eks --region us-east-1
kubectl get nodes                    # 2 nœuds Ready
```

## 6. Jenkins

1. Ouvrir l'adresse de la sortie `jenkins.adresse` (attendre 5 min après l'apply : l'image se construit).
2. Mot de passe initial : commande `jenkins.mot_de_passe` (clé `labsuser.pem` téléchargée depuis *AWS Details*).
3. **Install suggested plugins**, créer le compte.
4. **Manage Jenkins → Credentials** : ajouter un *Username with password* (votre login GitHub + un *token* GitHub
   en lecture seule sur le dépôt privé).
5. **New Item** `gardien` → Pipeline → *Pipeline script from SCM* → Git →
   `https://github.com/nouha-bouti/gardien.git` + ces identifiants → Script Path `Jenkinsfile`.
6. **Build Now** une première fois (Jenkins découvre alors les paramètres du Jenkinsfile ; ce build n°1 est en `local`).
   Puis **Build with Parameters** → `CIBLE = aws`. Ce build (n°2) pousse les images `:2` dans ECR,
   puis s'arrête proprement (« premier déploiement : voir DEPLOIEMENT.md »).

## 7. Premier déploiement Kubernetes (une fois)

Dans `k8s/overlays/aws/kustomization.yaml` : remplacer `COMPTE` (3 fois) par la sortie `compte`,
et `newTag: "1"` (2 fois) par le **numéro du build Jenkins** qui a poussé les images (ex. `"2"`).

```powershell
kubectl apply -f k8s/base/namespace.yaml
kubectl create secret generic gardien-secrets -n gardien --from-env-file=.env
$mdp = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 24 | ForEach-Object { [char]$_ })
kubectl create secret generic gardien-db -n gardien --from-literal=POSTGRES_PASSWORD=$mdp
kubectl apply -k k8s/overlays/aws
kubectl get pods -n gardien -w                       # tout Running / Ready
kubectl get svc web -n gardien                       # EXTERNAL-IP = adresse du Load Balancer
```

Puis :

1. Mettre l'adresse dans `k8s/overlays/aws/kustomization.yaml` (`ADRESSE-DU-LB`) et `kubectl apply -k k8s/overlays/aws`.
2. Mettre la même adresse dans `terraform.tfvars` (`adresse_lb = "..."`) et relancer
   `terraform -chdir=infra/terraform/aws apply` : les Lambda connaissent maintenant l'API.
3. `git commit` + `git push` de l'overlay (le n° de compte n'est pas un secret).

À partir de là, chaque **Build with Parameters → aws** : tests → images → Trivy → ECR → `kubectl set image`
→ attente du rolling update → **retour arrière automatique** si un pod ne démarre pas → test de `/api/sante`.

## 8. Monitoring sur EKS

```powershell
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
kubectl create namespace monitoring
$g = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 16 | ForEach-Object { [char]$_ })
kubectl create secret generic grafana-admin -n monitoring --from-literal=admin-user=admin --from-literal=admin-password=$g
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack -n monitoring -f k8s/monitoring/values.yaml --wait
kubectl apply -f k8s/monitoring/servicemonitor.yaml -f k8s/monitoring/prometheusrule.yaml
kubectl port-forward -n monitoring svc/monitoring-grafana 3000:80
```

Grafana reste privé (port-forward) : rien de plus n'est ouvert sur Internet.

## 9. Tester sur AWS

| Test | Commande | Attendu |
| --- | --- | --- |
| Application | `http://<LB>` | Tableau de bord, mission, QR code |
| Audit | `aws dynamodb scan --table-name gardien-audit --max-items 5` | Décisions |
| Chaîne d'incident | `aws sns publish --topic-arn <sortie services.alertes> --message "CPU 92 %"` | — |
| Incident | `aws dynamodb scan --table-name gardien-incidents` | Une ligne + rapport dans `s3://gardien-rapports-<compte>` |
| Vraie alarme | `.\scripts\test-charge.ps1` 10 min | Alarme `gardien-cpu-noeuds-eleve` → incident |
| HPA | `kubectl get hpa -n gardien -w` | 2 → 5 copies de l'api |

## 10. Tout supprimer (obligatoire en fin de session)

```bash
bash scripts/cleanup.sh          # Git Bash : namespaces k8s (Load Balancer, disques) puis terraform destroy
bash scripts/cleanup.sh --tout   # à la toute fin du projet : aussi le bucket d'état
```

Le script vérifie à la fin qu'il ne reste ni cluster, ni EC2, ni disque, ni Load Balancer.

## Sécurité : à retenir

- Aucune clé AWS dans Git, dans Jenkins ou dans le cluster : tout passe par **LabRole**.
- `.env`, `terraform.tfvars`, `backend.hcl` et les `*.tfstate` sont ignorés par Git.
- Les secrets Kubernetes sont créés depuis `.env` ou tirés au hasard, jamais écrits dans un YAML.
- Jenkins n'a que les droits « mettre à jour les images » dans le namespace `gardien` (`jenkins-rbac.yaml`).
- Jenkins et SSH limités à votre IP (`acces_jenkins`). Grafana et Prometheus ne sont pas exposés.
- ECR : versions immuables et scan à l'envoi ; Trivy bloque le pipeline si faille critique corrigeable.

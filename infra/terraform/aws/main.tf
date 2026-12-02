# Gardien sur AWS (Learner Lab) : réseau, cluster EKS, ECR, Jenkins et services autour du cluster.
#
# Avant : étape 0 (../etat) faite une fois, et  python lambdas/build.py
#   cd infra/terraform/aws
#   terraform init -backend-config=backend.hcl
#   terraform apply                       (≈ 15-20 min, surtout le cluster EKS)
#   ... déploiement Kubernetes, puis adresse_lb dans terraform.tfvars et :
#   terraform apply                       (les Lambda connaissent alors l'adresse de l'API)
#   terraform destroy                     à la fin (Load Balancer supprimé AVANT : voir DEPLOIEMENT.md)
#
# Learner Lab : on ne peut pas créer de rôle IAM. Tout utilise LabRole / LabInstanceProfile.
# Aucune clé AWS n'est écrite dans ces fichiers ni dans Git.

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 5.80, < 7.0" }
  }
  # Valeurs dans backend.hcl (donné par la sortie « backend_hcl » de ../etat)
  backend "s3" {}
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Projet = var.projet, GerePar = "terraform" }
  }
}

data "aws_caller_identity" "moi" {}

# Rôle fourni par AWS Academy, utilisé par EKS, les nœuds et les Lambda
data "aws_iam_role" "lab" {
  name = "LabRole"
}

locals {
  compte  = data.aws_caller_identity.moi.account_id
  cluster = "${var.projet}-eks"
}

module "services" {
  source = "../modules/services"

  projet             = var.projet
  suffixe_buckets    = local.compte
  role_lambda_arn    = data.aws_iam_role.lab.arn
  dossier_lambdas    = "${path.root}/../../../lambdas/build"
  api_url            = var.adresse_lb != "" ? "http://${var.adresse_lb}/api" : "http://adresse-pas-encore-connue/api"
  interne_token      = var.interne_token
  email_mode         = var.email_mode
  email_expediteur   = var.email_expediteur
  email_mot_de_passe = var.email_mot_de_passe
  email_alertes      = var.email_alertes
}

# COUCHE « SOCLE » : ce qui reste entre les sessions et ne coûte (presque) rien.
#   VPC + sous-réseaux publics (gratuits), dépôts ECR (images, quelques centimes par mois),
#   SQS, DynamoDB, S3, 5 Lambda, EventBridge, SNS, alarmes (module services),
#   et la surveillance du budget : Lambda « budget » + emails tous les 5 $.
#
# Créée une fois (bash scripts/aws-demarrer.sh s'en charge), jamais détruite entre deux essais.
# Ce qui coûte cher (EKS, nœuds EC2, Jenkins, Load Balancer) est dans ../session.
#
# Learner Lab : on ne peut pas créer de rôle IAM. Tout utilise le rôle existant LabRole.
# Aucune clé AWS n'est écrite dans ces fichiers ni dans Git.

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 5.80, < 7.0" }
  }
  # bucket, table de verrous et clé « gardien/socle.tfstate » : passés par scripts/aws-demarrer.sh
  backend "s3" {}
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Projet = var.projet, GerePar = "terraform", Couche = "socle" }
  }
}

data "aws_caller_identity" "moi" {}

# Rôle fourni par AWS Academy (Learner Lab) : utilisé par toutes les Lambda
data "aws_iam_role" "lab" {
  name = "LabRole"
}

locals {
  compte  = data.aws_caller_identity.moi.account_id
  cluster = "${var.projet}-eks" # nom du cluster créé par la couche session (étiquettes des sous-réseaux)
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
  email_alertes      = var.email_incidents
  email_validation   = var.email_manager
  # Buckets S3 créés par scripts/aws-demarrer.sh (AWS CLI) : le Learner Lab interdit
  # s3:GetBucketObjectLockConfiguration, lu par la ressource Terraform aws_s3_bucket.
  creer_buckets = false
}

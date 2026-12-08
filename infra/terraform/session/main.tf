# COUCHE « SESSION » : tout ce qui coûte, créé au début d'un essai et DÉTRUIT à la fin.
#   cluster EKS (0,10 $/h) + 2 nœuds t3.medium (2 x 0,0416 $/h) + modules EKS,
#   EC2 Jenkins facultative (0,0416 $/h), alarme CPU des nœuds.
#   Le Load Balancer et les disques EBS sont créés ensuite par Kubernetes (scripts/aws-demarrer.sh).
#
#   bash scripts/aws-demarrer.sh   ->  terraform apply  de cette couche (≈ 15-20 min), puis déploiement
#   bash scripts/aws-arreter.sh    ->  ressources Kubernetes supprimées, puis terraform destroy de cette couche
#
# Elle lit le réseau, l'ECR et le topic d'alertes dans l'état de la couche socle (terraform_remote_state).
# Learner Lab : cluster, nœuds et Jenkins utilisent LabRole / LabInstanceProfile (aucun rôle créé).

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws    = { source = "hashicorp/aws", version = ">= 5.80, < 7.0" }
    random = { source = "hashicorp/random", version = ">= 3.5" }
  }
  # bucket, table de verrous et clé « gardien/session.tfstate » : passés par scripts/aws-demarrer.sh
  backend "s3" {}
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Projet = var.projet, GerePar = "terraform", Couche = "session" }
  }
}

# Rôle fourni par AWS Academy, utilisé par EKS et les nœuds
data "aws_iam_role" "lab" {
  name = "LabRole"
}

data "terraform_remote_state" "socle" {
  backend = "s3"
  config = {
    bucket = var.etat_bucket
    key    = "gardien/socle.tfstate"
    region = var.region
  }
}

locals {
  socle   = data.terraform_remote_state.socle.outputs
  cluster = local.socle.cluster
}

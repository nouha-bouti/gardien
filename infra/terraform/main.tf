# Gardien sur AWS : toute l'infrastructure décrite en code.
#   terraform init && terraform apply        crée tout
#   terraform destroy                        supprime tout (plus aucune facture)

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 5.80" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Projet = var.projet, GerePar = "terraform" }
  }
}

data "aws_caller_identity" "moi" {}
data "aws_availability_zones" "zones" { state = "available" }

locals {
  compte   = data.aws_caller_identity.moi.account_id
  suffixe  = "${local.compte}-${var.region}"
  site_url = "https://${aws_cloudfront_distribution.site.domain_name}"

  # Mode « compte d'école » (AWS Academy Learner Lab) : rôles IAM déjà fournis
  role_lab = var.role_existant != ""

  # Utilisateurs : "email=magasin,email=magasin" pour l'API
  utilisateurs_texte = join(",", [for email, magasin in var.utilisateurs : "${lower(email)}=${magasin}"])

  lambdas = {
    notifications    = { timeout = 30, memoire = 256 }
    import_catalogue = { timeout = 60, memoire = 256 }
    expiration       = { timeout = 30, memoire = 128 }
    rapport          = { timeout = 120, memoire = 512 }
  }
}

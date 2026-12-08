# ÉTAPE 0 — à lancer UNE SEULE FOIS par compte AWS (état stocké sur le PC, dans ce dossier).
# Crée l'endroit où Terraform rangera l'état des couches socle et session :
#   - un bucket S3 versionné et chiffré  (le fichier d'état)
#   - une table DynamoDB                  (le verrou : deux personnes ne peuvent pas lancer apply en même temps)
#
#   cd infra/terraform/etat
#   terraform init
#   terraform apply
# (scripts/aws-demarrer.sh le fait tout seul la première fois, puis réutilise le bucket et la table)
# Ce bucket et cette table restent jusqu'à la fin du projet : ils ne coûtent presque rien.

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 5.80, < 7.0" }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Projet = var.projet, GerePar = "terraform", Partie = "etat" }
  }
}

variable "region" {
  type    = string
  default = "us-east-1" # seule région du Learner Lab
}

variable "projet" {
  type    = string
  default = "gardien"
}

data "aws_caller_identity" "moi" {}

locals {
  compte = data.aws_caller_identity.moi.account_id
}

resource "aws_s3_bucket" "etat" {
  bucket        = "${var.projet}-tfstate-${local.compte}"
  force_destroy = true # compte d'école : on doit pouvoir tout supprimer à la fin
}

resource "aws_s3_bucket_versioning" "etat" {
  bucket = aws_s3_bucket.etat.id
  versioning_configuration { status = "Enabled" } # on peut revenir à un ancien état
}

resource "aws_s3_bucket_server_side_encryption_configuration" "etat" {
  bucket = aws_s3_bucket.etat.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_public_access_block" "etat" {
  bucket                  = aws_s3_bucket.etat.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_dynamodb_table" "verrou" {
  name         = "${var.projet}-tf-verrous"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"
  attribute {
    name = "LockID"
    type = "S"
  }
}

output "bucket" {
  value = aws_s3_bucket.etat.id
}

output "table_verrous" {
  value = aws_dynamodb_table.verrou.name
}

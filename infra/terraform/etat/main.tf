# ÉTAPE 0 — à lancer UNE SEULE FOIS par compte AWS (état stocké sur le PC, dans ce dossier).
# Crée l'endroit où Terraform rangera l'état de TOUTE l'infrastructure :
#   - un bucket S3 versionné et chiffré  (le fichier d'état)
#   - une table DynamoDB                  (le verrou : deux personnes ne peuvent pas lancer apply en même temps)
#   - un budget AWS (si le Learner Lab l'autorise)
#
#   cd infra/terraform/etat
#   terraform init
#   terraform apply
#   -> recopier la sortie « backend_hcl » dans infra/terraform/aws/backend.hcl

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

variable "creer_budget" {
  description = "Créer une alerte de budget (mettre false si le Learner Lab répond AccessDenied)"
  type        = bool
  default     = false
}

variable "budget_mensuel" {
  description = "Montant en dollars au-delà duquel on est prévenu"
  type        = number
  default     = 40
}

variable "email_budget" {
  type    = string
  default = ""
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

resource "aws_budgets_budget" "mensuel" {
  count        = var.creer_budget && var.email_budget != "" ? 1 : 0
  name         = "${var.projet}-budget"
  budget_type  = "COST"
  limit_amount = tostring(var.budget_mensuel)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.email_budget]
  }
}

output "backend_hcl" {
  description = "À recopier dans infra/terraform/aws/backend.hcl"
  value       = <<-EOT
    bucket         = "${aws_s3_bucket.etat.id}"
    key            = "gardien/aws.tfstate"
    region         = "${var.region}"
    dynamodb_table = "${aws_dynamodb_table.verrou.name}"
    encrypt        = true
  EOT
}

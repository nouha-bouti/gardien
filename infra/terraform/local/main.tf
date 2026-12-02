# Terraform contre LocalStack (le « faux AWS » sur le PC) : 0 $, pour tester le module « services »
# exactement comme sur AWS, avant la vraie session Learner Lab.
#
# Avant : docker compose up -d localstack   et   python lambdas/build.py
#   cd infra/terraform/local
#   terraform init
#   terraform apply
#   terraform destroy
#
# Les noms commencent par « gardien-tf- » pour ne pas entrer en conflit avec ceux
# créés au démarrage de LocalStack par local/localstack/init.sh (gardien-audit, ...).
# État : fichier local (terraform.tfstate dans ce dossier, ignoré par Git).

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 5.80, < 7.0" }
  }
}

variable "localstack" {
  description = "Adresse de LocalStack vue depuis le PC"
  type        = string
  default     = "http://localhost:4566"
}

variable "interne_token" {
  description = "Même valeur que INTERNE_TOKEN dans .env"
  type        = string
  sensitive   = true
  default     = "gardien-local-test"
}

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
  s3_use_path_style           = true

  endpoints {
    cloudwatch     = var.localstack
    cloudwatchlogs = var.localstack
    dynamodb       = var.localstack
    events         = var.localstack
    iam            = var.localstack
    lambda         = var.localstack
    s3             = var.localstack
    sns            = var.localstack
    sqs            = var.localstack
    sts            = var.localstack
  }

  default_tags {
    tags = { Projet = "gardien", GerePar = "terraform", Environnement = "localstack" }
  }
}

module "services" {
  source = "../modules/services"

  projet          = "gardien-tf"
  suffixe_buckets = "local"
  role_lambda_arn = "arn:aws:iam::000000000000:role/LabRole" # LocalStack ne vérifie pas les rôles
  dossier_lambdas = "${path.root}/../../../lambdas/build"
  # Les Lambda tournent dans des conteneurs sur le réseau « gardien_default » (docker compose) :
  # elles joignent l'API par son nom de service.
  api_url        = "http://api:8000/api"
  interne_token  = var.interne_token
  email_mode     = "console"
  planifications = true
}

output "services" {
  value = {
    files     = module.services.files_sqs
    audit     = module.services.table_audit
    incidents = module.services.table_incidents
    fichiers  = module.services.bucket_fichiers
    rapports  = module.services.bucket_rapports
    alertes   = module.services.topic_alertes
    lambdas   = module.services.lambdas
  }
}

output "tester" {
  description = "Commandes pour vérifier la chaîne alarme -> SNS -> Lambda -> DynamoDB + S3"
  value       = <<-EOT
    aws --profile localstack sns publish --topic-arn ${module.services.topic_alertes} --message "Test Terraform : CPU 95 %"
    aws --profile localstack dynamodb scan --table-name ${module.services.table_incidents}
    aws --profile localstack s3 ls s3://${module.services.bucket_rapports} --recursive
  EOT
}

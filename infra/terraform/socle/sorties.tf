output "compte" {
  value = local.compte
}

output "vpc_id" {
  value = aws_vpc.principal.id
}

output "sous_reseaux" {
  value = aws_subnet.public[*].id
}

output "cluster" {
  value = local.cluster
}

output "registre_ecr" {
  value = "${local.compte}.dkr.ecr.${var.region}.amazonaws.com"
}

output "topic_alertes" {
  value = module.services.topic_alertes
}

output "bucket_fichiers" {
  value = module.services.bucket_fichiers
}

output "lambda_budget" {
  value = aws_lambda_function.budget.function_name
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

output "adresse_lb" {
  description = "Adresse du Load Balancer connue des Lambda (vide quand aucune session ne tourne)"
  value       = var.adresse_lb
}

output "lambda_import_arn" {
  description = "Lambda appelée quand un CSV « magasin-*.csv » arrive dans le bucket fichiers"
  value       = module.services.lambda_import_arn
}

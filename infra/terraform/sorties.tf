output "site" {
  description = "Adresse du tableau de bord Gardien"
  value       = local.site_url
}

output "page_connexion" {
  value = "https://${aws_cognito_user_pool_domain.connexion.domain}.auth.${var.region}.amazoncognito.com"
}

output "variables_github" {
  description = "À copier dans GitHub : Settings > Secrets and variables > Actions > Variables"
  value = {
    AWS_REGION      = var.region
    AWS_ROLE_ARN    = local.creer_github ? aws_iam_role.github[0].arn : "(Learner Lab : utilisez les secrets AWS_ACCESS_KEY_ID, etc.)"
    ECR_REPOSITORY  = aws_ecr_repository.backend.repository_url
    SITE_BUCKET     = aws_s3_bucket.site.id
    CF_DISTRIBUTION = aws_cloudfront_distribution.site.id
    INSTANCE_ID     = aws_instance.api.id
    SITE_URL        = local.site_url
    PROJET          = var.projet
  }
}

output "base_de_donnees" {
  value = aws_db_instance.postgres.address
}

output "tableau_de_bord_cloudwatch" {
  value = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${var.projet}"
}

output "se_connecter_au_serveur" {
  description = "Terminal sur l'EC2 sans SSH ni port ouvert (AWS Systems Manager)"
  value       = "aws ssm start-session --target ${aws_instance.api.id} --region ${var.region}"
}

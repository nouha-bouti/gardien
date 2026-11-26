# Le serveur : une instance EC2 qui fait tourner deux conteneurs Docker (API + worker)

resource "aws_ecr_repository" "backend" {
  name                 = "${var.projet}-backend"
  image_tag_mutability = "MUTABLE"
  force_delete         = true
  image_scanning_configuration { scan_on_push = true } # analyse de sécurité de chaque image
}

resource "aws_ecr_lifecycle_policy" "backend" {
  repository = aws_ecr_repository.backend.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Garder les 5 dernières images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 5 }
      action       = { type = "expire" }
    }]
  })
}

data "aws_ssm_parameter" "ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

# Adresse IP fixe : CloudFront pointe toujours vers le bon serveur, même après un arrêt
resource "aws_eip" "api" {
  domain = "vpc"
  tags   = { Name = "${var.projet}-api" }
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/${var.projet}/api"
  retention_in_days = 14
}

resource "aws_cloudwatch_log_group" "worker" {
  name              = "/${var.projet}/worker"
  retention_in_days = 14
}

locals {
  image = "${aws_ecr_repository.backend.repository_url}:latest"

  # Variables NON secrètes de l'application (les secrets viennent de Secrets Manager)
  app_env = {
    AWS_REGION            = var.region
    AWS_DEFAULT_REGION    = var.region
    SECRET_ID             = aws_secretsmanager_secret.app.arn
    DB_HOST               = aws_db_instance.postgres.address
    DB_NAME               = "gardien"
    DB_USER               = "gardien"
    DB_SSLMODE            = "require"
    QUEUE_MODE            = "sqs"
    SQS_MISSIONS_URL      = aws_sqs_queue.missions.url
    SQS_NOTIFICATIONS_URL = aws_sqs_queue.notifications.url
    AUTH_MODE             = "cognito"
    COGNITO_USER_POOL_ID  = aws_cognito_user_pool.utilisateurs.id
    COGNITO_CLIENT_ID     = aws_cognito_user_pool_client.site.id
    PUBLIC_URL            = local.site_url
    CATALOGUE_BUCKET      = aws_s3_bucket.fichiers.id
    SERVIR_FRONTEND       = "0"
    BASE_URL              = "https://generativelanguage.googleapis.com/v1beta/openai/"
    MODEL_NAME            = var.model_name
    MOCK                  = var.mock ? "1" : "0"
    EMAIL_MANAGER         = var.email_validateur
    UTILISATEURS_INITIAUX = local.utilisateurs_texte
  }
}

resource "aws_instance" "api" {
  ami                    = data.aws_ssm_parameter.ami.value
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.ec2.id]
  iam_instance_profile   = local.role_lab ? var.profil_instance_existant : aws_iam_instance_profile.ec2[0].name

  # IMDSv2 obligatoire ; 2 sauts pour que les conteneurs Docker obtiennent les droits du rôle
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 20
    encrypted   = true
  }

  user_data = templatefile("${path.module}/demarrage.sh.tftpl", {
    region   = var.region
    registre = split("/", aws_ecr_repository.backend.repository_url)[0]
    image    = local.image
    app_env  = join("\n", [for k, v in local.app_env : "${k}=${v}"])
    log_api  = aws_cloudwatch_log_group.api.name
    log_wkr  = aws_cloudwatch_log_group.worker.name
  })
  user_data_replace_on_change = true

  tags = { Name = "${var.projet}-api" }

  depends_on = [aws_db_instance.postgres]
}

resource "aws_eip_association" "api" {
  instance_id   = aws_instance.api.id
  allocation_id = aws_eip.api.id
}

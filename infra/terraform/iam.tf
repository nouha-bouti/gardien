# Rôles IAM : chaque service a seulement les droits dont il a besoin (moindre privilège).
# Aucune clé d'accès AWS n'est écrite dans le code ni sur le serveur.
# En mode Learner Lab (role_existant = "LabRole"), on utilise les rôles fournis par l'école.

# --- EC2 (API + worker) -----------------------------------------------------------

resource "aws_iam_role" "ec2" {
  count = local.role_lab ? 0 : 1
  name  = "${var.projet}-ec2"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "ec2_ssm" {
  count      = local.role_lab ? 0 : 1
  role       = aws_iam_role.ec2[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore" # Session Manager + déploiement
}

resource "aws_iam_role_policy" "ec2" {
  count = local.role_lab ? 0 : 1
  name  = "gardien-app"
  role  = aws_iam_role.ec2[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "LireImages", Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = "*" },
      { Effect = "Allow", Action = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"],
      Resource = aws_ecr_repository.backend.arn },
      { Sid    = "Files", Effect = "Allow",
        Action = ["sqs:SendMessage", "sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"],
      Resource = [aws_sqs_queue.missions.arn, aws_sqs_queue.notifications.arn] },
      { Sid = "Secrets", Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = aws_secretsmanager_secret.app.arn },
      { Sid = "DepotCatalogue", Effect = "Allow", Action = ["s3:PutObject"], Resource = "${aws_s3_bucket.fichiers.arn}/magasin-*" },
      { Sid = "Logs", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"],
      Resource = ["${aws_cloudwatch_log_group.api.arn}:*", "${aws_cloudwatch_log_group.worker.arn}:*"] },
    ]
  })
}

resource "aws_iam_instance_profile" "ec2" {
  count = local.role_lab ? 0 : 1
  name  = "${var.projet}-ec2"
  role  = aws_iam_role.ec2[0].name
}

# --- Lambda ----------------------------------------------------------------------------

resource "aws_iam_role" "lambda" {
  count = local.role_lab ? 0 : 1
  name  = "${var.projet}-lambda"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "lambda.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_logs" {
  count      = local.role_lab ? 0 : 1
  role       = aws_iam_role.lambda[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "lambda" {
  count = local.role_lab ? 0 : 1
  name  = "gardien-lambda"
  role  = aws_iam_role.lambda[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid    = "LireNotifications", Effect = "Allow",
        Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes", "sqs:ChangeMessageVisibility"],
      Resource = aws_sqs_queue.notifications.arn },
      { Sid = "LireCatalogues", Effect = "Allow", Action = ["s3:GetObject"], Resource = "${aws_s3_bucket.fichiers.arn}/magasin-*" },
      { Sid = "EcrireQrEtRapports", Effect = "Allow", Action = ["s3:PutObject"],
      Resource = ["${aws_s3_bucket.fichiers.arn}/qr/*", "${aws_s3_bucket.fichiers.arn}/rapports/*"] },
      { Sid = "Emails", Effect = "Allow", Action = ["ses:SendRawEmail", "ses:SendEmail"], Resource = "*" },
      { Sid = "Secrets", Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = aws_secretsmanager_secret.app.arn },
    ]
  })
}

data "aws_iam_role" "lab" {
  count = local.role_lab ? 1 : 0
  name  = var.role_existant
}

locals {
  role_lambda_arn = local.role_lab ? data.aws_iam_role.lab[0].arn : aws_iam_role.lambda[0].arn
}

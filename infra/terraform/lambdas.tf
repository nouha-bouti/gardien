# Les 4 fonctions Lambda. Construire les paquets avant :  python lambdas/build.py

resource "aws_cloudwatch_log_group" "lambda" {
  for_each          = local.lambdas
  name              = "/aws/lambda/${var.projet}-${replace(each.key, "_", "-")}"
  retention_in_days = 14
}

resource "aws_lambda_function" "f" {
  for_each         = local.lambdas
  function_name    = "${var.projet}-${replace(each.key, "_", "-")}"
  role             = local.role_lambda_arn
  runtime          = "python3.12"
  architectures    = ["x86_64"]
  handler          = "handler.handler"
  filename         = "${path.module}/../../lambdas/build/${each.key}.zip"
  source_code_hash = filebase64sha256("${path.module}/../../lambdas/build/${each.key}.zip")
  timeout          = each.value.timeout
  memory_size      = each.value.memoire

  environment {
    variables = {
      API_URL          = "${local.site_url}/api"
      SECRET_ID        = aws_secretsmanager_secret.app.arn
      EMAIL_MODE       = var.email_mode
      EMAIL_EXPEDITEUR = var.email_expediteur
      FICHIERS_BUCKET  = aws_s3_bucket.fichiers.id
    }
  }

  depends_on = [aws_cloudwatch_log_group.lambda]
}

# SQS « notifications » -> Lambda notifications (5 messages max par appel)
resource "aws_lambda_event_source_mapping" "notifications" {
  event_source_arn        = aws_sqs_queue.notifications.arn
  function_name           = aws_lambda_function.f["notifications"].arn
  batch_size              = 5
  function_response_types = ["ReportBatchItemFailures"]
}

# Dépôt d'un CSV dans S3 -> Lambda import_catalogue
resource "aws_lambda_permission" "s3_import" {
  statement_id  = "S3Import"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.f["import_catalogue"].function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.fichiers.arn
}

resource "aws_s3_bucket_notification" "import" {
  bucket = aws_s3_bucket.fichiers.id
  lambda_function {
    lambda_function_arn = aws_lambda_function.f["import_catalogue"].arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "magasin-"
    filter_suffix       = ".csv"
  }
  depends_on = [aws_lambda_permission.s3_import]
}

# Amazon EventBridge : expiration toutes les heures, rapport chaque soir à 19 h (Algérie = UTC+1)
resource "aws_cloudwatch_event_rule" "planning" {
  for_each = {
    expiration = { horaire = "rate(1 hour)", description = "Refuser les demandes sans réponse" }
    rapport    = { horaire = "cron(0 18 * * ? *)", description = "Rapport PDF du soir (19 h en Algérie)" }
  }
  name                = "${var.projet}-${each.key}"
  description         = each.value.description
  schedule_expression = each.value.horaire
}

resource "aws_cloudwatch_event_target" "planning" {
  for_each = aws_cloudwatch_event_rule.planning
  rule     = each.value.name
  arn      = aws_lambda_function.f[each.key].arn
}

resource "aws_lambda_permission" "planning" {
  for_each      = aws_cloudwatch_event_rule.planning
  statement_id  = "EventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.f[each.key].function_name
  principal     = "events.amazonaws.com"
  source_arn    = each.value.arn
}

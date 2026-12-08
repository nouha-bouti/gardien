# Les 5 fonctions Lambda. Construire les paquets AVANT :  python lambdas/build.py
#   notifications     SQS « notifications »  -> email de validation avec QR code
#   import_catalogue  CSV déposé dans S3     -> catalogue du magasin mis à jour
#   expiration        toutes les heures      -> refuse les demandes restées sans réponse
#   rapport           chaque soir à 19 h     -> PDF de la journée dans S3
#   incident          alarme (SNS)           -> incident dans DynamoDB + rapport JSON dans S3

locals {
  lambdas = {
    notifications    = { timeout = 30, memoire = 256 }
    import_catalogue = { timeout = 60, memoire = 256 }
    expiration       = { timeout = 30, memoire = 128 }
    rapport          = { timeout = 120, memoire = 512 }
    incident         = { timeout = 30, memoire = 128 }
  }

  # Variables communes. Pas de Secrets Manager : lambdas/commun/outils.py lit d'abord l'environnement.
  # (les valeurs vides sont retirées ; les secrets sont ajoutés à part car marqués « sensitive »)
  env_commun = merge(
    { for k, v in {
      API_URL          = var.api_url
      EMAIL_MODE       = var.email_mode
      EMAIL_EXPEDITEUR = var.email_expediteur
      FICHIERS_BUCKET  = local.buckets.fichiers
    } : k => v if v != "" },
    { INTERNE_TOKEN = var.interne_token },
    { for k, v in { EMAIL_MOT_DE_PASSE = var.email_mot_de_passe } : k => v if var.email_mode == "smtp" },
  )

  env_propre = {
    notifications = { for k, v in {
      TOPIC_VALIDATIONS = try(aws_sns_topic.validations[0].arn, "")
    } : k => v if v != "" }
    incident = {
      INCIDENTS_TABLE = aws_dynamodb_table.incidents.name
      RAPPORTS_BUCKET = local.buckets.rapports
    }
  }
}

resource "aws_cloudwatch_log_group" "lambda" {
  for_each          = local.lambdas
  name              = "/aws/lambda/${var.projet}-${replace(each.key, "_", "-")}"
  retention_in_days = 14
}

resource "aws_lambda_function" "f" {
  for_each         = local.lambdas
  function_name    = "${var.projet}-${replace(each.key, "_", "-")}"
  role             = var.role_lambda_arn
  runtime          = "python3.12"
  architectures    = ["x86_64"]
  handler          = "handler.handler"
  filename         = "${var.dossier_lambdas}/${each.key}.zip"
  source_code_hash = filebase64sha256("${var.dossier_lambdas}/${each.key}.zip")
  timeout          = each.value.timeout
  memory_size      = each.value.memoire

  environment {
    variables = merge(local.env_commun, try(local.env_propre[each.key], {}))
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

# Dépôt d'un CSV « magasin-*.csv » dans S3 -> Lambda import_catalogue
resource "aws_lambda_permission" "s3_import" {
  statement_id  = "S3Import"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.f["import_catalogue"].function_name
  principal     = "s3.amazonaws.com"
  source_arn    = "arn:aws:s3:::${local.buckets.fichiers}"
}

# Sur AWS (creer_buckets = false) : posée par scripts/aws-demarrer.sh avec l'AWS CLI
resource "aws_s3_bucket_notification" "import" {
  count  = var.creer_buckets ? 1 : 0
  bucket = aws_s3_bucket.b["fichiers"].id
  lambda_function {
    lambda_function_arn = aws_lambda_function.f["import_catalogue"].arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "magasin-"
    filter_suffix       = ".csv"
  }
  depends_on = [aws_lambda_permission.s3_import]
}

moved {
  from = aws_s3_bucket_notification.import
  to   = aws_s3_bucket_notification.import[0]
}

# Amazon EventBridge : expiration toutes les heures, rapport chaque soir à 19 h (Algérie = UTC+1)
resource "aws_cloudwatch_event_rule" "planning" {
  for_each = { for k, v in {
    expiration = { horaire = "rate(1 hour)", description = "Refuser les demandes sans reponse" }
    rapport    = { horaire = "cron(0 18 * * ? *)", description = "Rapport PDF du soir (19 h en Algerie)" }
  } : k => v if var.planifications }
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

# Alertes : alarme CloudWatch -> topic SNS -> Lambda « incident » (+ email si demandé)
# La racine aws/ ajoute une alarme sur le CPU des nœuds EKS, branchée sur le même topic.

resource "aws_sns_topic" "alertes" {
  name = "${var.projet}-alertes"
}

resource "aws_sns_topic_subscription" "incident" {
  topic_arn = aws_sns_topic.alertes.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.f["incident"].arn
}

resource "aws_lambda_permission" "sns_incident" {
  statement_id  = "SNSAlertes"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.f["incident"].function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.alertes.arn
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.email_alertes != "" ? 1 : 0
  topic_arn = aws_sns_topic.alertes.arn
  protocol  = "email" # confirmer l'abonnement dans l'email reçu
  endpoint  = var.email_alertes
}

locals {
  alarmes = {
    missions-en-erreur = {
      description = "Des missions ont echoue 3 fois (file des messages en erreur)"
      namespace   = "AWS/SQS", metrique = "ApproximateNumberOfMessagesVisible", stat = "Maximum", seuil = 1
      dimensions  = { QueueName = aws_sqs_queue.missions_dlq.name }
    }
    emails-en-erreur = {
      description = "Des emails de validation n'ont pas pu partir"
      namespace   = "AWS/SQS", metrique = "ApproximateNumberOfMessagesVisible", stat = "Maximum", seuil = 1
      dimensions  = { QueueName = aws_sqs_queue.notifications_dlq.name }
    }
    lambda-notifications-erreurs = {
      description = "La Lambda notifications a echoue"
      namespace   = "AWS/Lambda", metrique = "Errors", stat = "Sum", seuil = 1
      dimensions  = { FunctionName = aws_lambda_function.f["notifications"].function_name }
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "a" {
  for_each            = local.alarmes
  alarm_name          = "${var.projet}-${each.key}"
  alarm_description   = each.value.description
  namespace           = each.value.namespace
  metric_name         = each.value.metrique
  statistic           = each.value.stat
  period              = 300
  evaluation_periods  = 1
  threshold           = each.value.seuil
  comparison_operator = "GreaterThanOrEqualToThreshold"
  dimensions          = each.value.dimensions
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alertes.arn]
  ok_actions          = [aws_sns_topic.alertes.arn]
}

# Emails de validation par Amazon SNS : secours quand Gmail (SMTP) est injoignable depuis AWS
# (Learner Lab). Le validateur doit confirmer l'abonnement (email « Subscription Confirmation »).
resource "aws_sns_topic" "validations" {
  count = var.email_validation != "" ? 1 : 0
  name  = "${var.projet}-validations"
}

resource "aws_sns_topic_subscription" "validation" {
  count     = var.email_validation != "" ? 1 : 0
  topic_arn = aws_sns_topic.validations[0].arn
  protocol  = "email"
  endpoint  = var.email_validation
}

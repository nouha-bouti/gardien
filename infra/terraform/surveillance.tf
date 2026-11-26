# Amazon CloudWatch (métriques, alarmes, tableau de bord), SNS (alertes) et AWS Budgets

resource "aws_sns_topic" "alertes" {
  name = "${var.projet}-alertes"
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alertes.arn
  protocol  = "email" # confirmer l'abonnement dans l'email reçu
  endpoint  = var.email_alertes
}

# Métrique métier tirée des logs du worker : une ligne JSON par décision du gardien
resource "aws_cloudwatch_log_metric_filter" "decisions" {
  for_each       = { ActionsAutorisees = "autorise", ActionsEnAttente = "pause", ActionsBloquees = "bloque" }
  name           = "${var.projet}-${each.key}"
  log_group_name = aws_cloudwatch_log_group.worker.name
  pattern        = "{ $.evenement = \"decision\" && $.decision = \"${each.value}\" }"
  metric_transformation {
    name          = each.key
    namespace     = "Gardien"
    value         = "1"
    default_value = "0"
  }
}

locals {
  alarmes = {
    beaucoup-de-blocages = {
      description = "Plus de 5 actions bloquées en 1 heure : l'agent se comporte peut-être mal"
      namespace   = "Gardien", metrique = "ActionsBloquees", stat = "Sum", periode = 3600, seuil = 5, dimensions = {}
    }
    missions-en-erreur = {
      description = "Des missions ont échoué 3 fois (file des messages en erreur)"
      namespace   = "AWS/SQS", metrique = "ApproximateNumberOfMessagesVisible", stat = "Maximum", periode = 300, seuil = 1
      dimensions  = { QueueName = aws_sqs_queue.missions_dlq.name }
    }
    emails-en-erreur = {
      description = "Des emails de validation n'ont pas pu partir"
      namespace   = "AWS/SQS", metrique = "ApproximateNumberOfMessagesVisible", stat = "Maximum", periode = 300, seuil = 1
      dimensions  = { QueueName = aws_sqs_queue.notifications_dlq.name }
    }
    lambda-erreurs = {
      description = "La Lambda notifications a échoué"
      namespace   = "AWS/Lambda", metrique = "Errors", stat = "Sum", periode = 300, seuil = 1
      dimensions  = { FunctionName = aws_lambda_function.f["notifications"].function_name }
    }
    serveur-en-panne = {
      description = "L'EC2 ne répond plus aux contrôles de santé"
      namespace   = "AWS/EC2", metrique = "StatusCheckFailed", stat = "Maximum", periode = 60, seuil = 1
      dimensions  = { InstanceId = aws_instance.api.id }
    }
    base-surchargee = {
      description = "La base de données dépasse 80 % de CPU"
      namespace   = "AWS/RDS", metrique = "CPUUtilization", stat = "Average", periode = 300, seuil = 80
      dimensions  = { DBInstanceIdentifier = aws_db_instance.postgres.identifier }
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
  period              = each.value.periode
  evaluation_periods  = 1
  threshold           = each.value.seuil
  comparison_operator = "GreaterThanOrEqualToThreshold"
  dimensions          = each.value.dimensions
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alertes.arn]
  ok_actions          = [aws_sns_topic.alertes.arn]
}

# Réparation automatique si le matériel AWS sous l'EC2 tombe en panne
resource "aws_cloudwatch_metric_alarm" "recuperation" {
  alarm_name          = "${var.projet}-recuperation-auto"
  alarm_description   = "Panne matérielle AWS : l'instance est déplacée automatiquement"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_System"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  dimensions          = { InstanceId = aws_instance.api.id }
  alarm_actions       = ["arn:aws:automate:${var.region}:ec2:recover", aws_sns_topic.alertes.arn]
}

resource "aws_cloudwatch_dashboard" "gardien" {
  dashboard_name = var.projet
  dashboard_body = jsonencode({
    widgets = [
      { type = "metric", x = 0, y = 0, width = 12, height = 6, properties = {
        title   = "Décisions du gardien", region = var.region, stat = "Sum", period = 300, view = "timeSeries", stacked = true
        metrics = [["Gardien", "ActionsAutorisees"], [".", "ActionsEnAttente"], [".", "ActionsBloquees"]]
      } },
      { type = "metric", x = 12, y = 0, width = 12, height = 6, properties = {
        title = "Files SQS (messages en attente)", region = var.region, stat = "Maximum", period = 60
        metrics = [["AWS/SQS", "ApproximateNumberOfMessagesVisible", "QueueName", aws_sqs_queue.missions.name],
        ["...", aws_sqs_queue.notifications.name], ["...", aws_sqs_queue.missions_dlq.name], ["...", aws_sqs_queue.notifications_dlq.name]]
      } },
      { type = "metric", x = 0, y = 6, width = 8, height = 6, properties = {
        title = "CPU", region = var.region, stat = "Average", period = 300
        metrics = [["AWS/EC2", "CPUUtilization", "InstanceId", aws_instance.api.id],
        ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", aws_db_instance.postgres.identifier]]
      } },
      { type = "metric", x = 8, y = 6, width = 8, height = 6, properties = {
        title = "Lambda : appels et erreurs", region = var.region, stat = "Sum", period = 300
        metrics = concat(
          [for k, f in aws_lambda_function.f : ["AWS/Lambda", "Invocations", "FunctionName", f.function_name]],
          [["AWS/Lambda", "Errors", "FunctionName", aws_lambda_function.f["notifications"].function_name]]
        )
      } },
      { type = "metric", x = 16, y = 6, width = 8, height = 6, properties = {
        title = "CloudFront : requêtes et erreurs", region = "us-east-1", stat = "Sum", period = 300
        metrics = [["AWS/CloudFront", "Requests", "DistributionId", aws_cloudfront_distribution.site.id, "Region", "Global"],
        [".", "5xxErrorRate", ".", ".", ".", ".", { stat = "Average" }]]
      } },
    ]
  })
}

resource "aws_budgets_budget" "mensuel" {
  count        = var.creer_budget ? 1 : 0
  name         = "${var.projet}-mensuel"
  budget_type  = "COST"
  limit_amount = tostring(var.budget_mensuel)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = [50, 90]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.email_alertes]
    }
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.email_alertes]
  }
}

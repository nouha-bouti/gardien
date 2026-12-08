# Surveillance du budget du Learner Lab (50 $) : un email tous les 5 $.
#
# Dans le Learner Lab, AWS Budgets et les alarmes de facturation ne sont en général pas disponibles.
# La Lambda « budget » estime donc le coût elle-même toutes les heures (ce qui tourne × prix publics),
# garde le total dans DynamoDB et publie sur le topic SNS « gardien-budget » à chaque palier de 5 $,
# ainsi qu'un rappel si une session payante tourne depuis plus de 4 heures.
# Elle fait partie du SOCLE : elle continue de surveiller même quand la session est arrêtée.

resource "aws_dynamodb_table" "budget" {
  name         = "${var.projet}-budget"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }
}

resource "aws_sns_topic" "budget" {
  name = "${var.projet}-budget"
}

# Un abonnement email par adresse : AWS envoie un email « Subscription Confirmation » à confirmer
resource "aws_sns_topic_subscription" "budget" {
  for_each  = toset(var.emails_budget)
  topic_arn = aws_sns_topic.budget.arn
  protocol  = "email"
  endpoint  = each.value
}

resource "aws_cloudwatch_log_group" "budget" {
  name              = "/aws/lambda/${var.projet}-budget"
  retention_in_days = 14
}

resource "aws_lambda_function" "budget" {
  function_name    = "${var.projet}-budget"
  role             = data.aws_iam_role.lab.arn # LabRole
  runtime          = "python3.12"
  handler          = "handler.handler"
  filename         = "${path.root}/../../../lambdas/build/budget.zip"
  source_code_hash = filebase64sha256("${path.root}/../../../lambdas/build/budget.zip")
  timeout          = 60
  memory_size      = 128

  environment {
    variables = {
      BUDGET_TABLE  = aws_dynamodb_table.budget.name
      TOPIC_ARN     = aws_sns_topic.budget.arn
      PALIER        = tostring(var.palier_budget)
      BUDGET_TOTAL  = tostring(var.budget_total)
      DEJA_DEPENSE  = tostring(var.deja_depense)
      RAPPEL_HEURES = tostring(var.rappel_heures)
    }
  }

  depends_on = [aws_cloudwatch_log_group.budget]
}

resource "aws_cloudwatch_event_rule" "budget" {
  name                = "${var.projet}-budget"
  description         = "Estimation horaire de la consommation du Learner Lab"
  schedule_expression = "rate(1 hour)"
}

resource "aws_cloudwatch_event_target" "budget" {
  rule = aws_cloudwatch_event_rule.budget.name
  arn  = aws_lambda_function.budget.arn
}

resource "aws_lambda_permission" "budget" {
  statement_id  = "EventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.budget.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.budget.arn
}

# Facultatif : vrais budgets AWS (5 notifications au plus par budget -> 2 budgets pour 10 paliers)
locals {
  paliers = [for i in range(1, floor(var.budget_total / var.palier_budget) + 1) : i * var.palier_budget]
  groupes_paliers = {
    for i, groupe in chunklist(local.paliers, 5) : "partie-${i + 1}" => groupe
  }
}

resource "aws_budgets_budget" "learner_lab" {
  for_each     = var.creer_budget_aws ? local.groupes_paliers : {}
  name         = "${var.projet}-${each.key}"
  budget_type  = "COST"
  limit_amount = tostring(var.budget_total)
  limit_unit   = "USD"
  time_unit    = "ANNUALLY"

  dynamic "notification" {
    for_each = each.value
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "ABSOLUTE_VALUE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = var.emails_budget
    }
  }
}

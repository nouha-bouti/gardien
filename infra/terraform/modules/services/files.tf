# Files d'attente Amazon SQS, chacune avec sa file des messages en erreur (DLQ).
# Les pods api et worker les trouvent par leur NOM (gardien-missions, gardien-notifications).

resource "aws_sqs_queue" "missions_dlq" {
  name                      = "${var.projet}-missions-dlq"
  message_retention_seconds = 1209600 # 14 jours pour enquêter
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "missions" {
  name                       = "${var.projet}-missions"
  visibility_timeout_seconds = 300 # une mission peut prendre du temps (appel au modèle)
  receive_wait_time_seconds  = 20  # attente longue : moins de requêtes, moins cher
  message_retention_seconds  = 86400
  sqs_managed_sse_enabled    = true
  redrive_policy             = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.missions_dlq.arn
    maxReceiveCount     = 3
  })
}

resource "aws_sqs_queue" "notifications_dlq" {
  name                      = "${var.projet}-notifications-dlq"
  message_retention_seconds = 1209600
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "notifications" {
  name                       = "${var.projet}-notifications"
  visibility_timeout_seconds = 180 # au moins 6 x le timeout de la Lambda
  message_retention_seconds  = 86400
  sqs_managed_sse_enabled    = true
  redrive_policy             = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.notifications_dlq.arn
    maxReceiveCount     = 3
  })
}

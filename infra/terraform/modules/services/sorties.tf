output "files_sqs" {
  value = {
    missions      = aws_sqs_queue.missions.url
    notifications = aws_sqs_queue.notifications.url
  }
}

output "table_audit" {
  value = aws_dynamodb_table.audit.name
}

output "table_incidents" {
  value = aws_dynamodb_table.incidents.name
}

output "bucket_fichiers" {
  value = aws_s3_bucket.b["fichiers"].id
}

output "bucket_rapports" {
  value = aws_s3_bucket.b["rapports"].id
}

output "topic_alertes" {
  value = aws_sns_topic.alertes.arn
}

output "lambdas" {
  value = { for k, f in aws_lambda_function.f : k => f.function_name }
}

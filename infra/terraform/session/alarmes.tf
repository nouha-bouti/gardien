# Alarme CPU des nœuds EKS -> topic SNS « gardien-alertes » -> Lambda incident
# (couche session : elle disparaît avec les nœuds ; les alarmes SQS et Lambda sont dans le socle)

resource "aws_cloudwatch_metric_alarm" "cpu_noeuds" {
  alarm_name          = "${var.projet}-cpu-noeuds-eleve"
  alarm_description   = "CPU moyen des noeuds EKS au-dessus de 75 % pendant 10 minutes"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  threshold           = 75
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  dimensions          = {
    AutoScalingGroupName = aws_eks_node_group.n.resources[0].autoscaling_groups[0].name
  }
  alarm_actions = [local.socle.topic_alertes]
  ok_actions    = [local.socle.topic_alertes]
}

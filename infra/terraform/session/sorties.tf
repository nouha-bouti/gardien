output "cluster" {
  value = aws_eks_cluster.c.name
}

output "configurer_kubectl" {
  value = "aws eks update-kubeconfig --name ${aws_eks_cluster.c.name} --region ${var.region}"
}

output "jenkins_adresse" {
  value = var.avec_jenkins ? "http://${aws_instance.jenkins[0].public_dns}:8080" : ""
}

output "jenkins_mot_de_passe" {
  description = "Utilisateur : admin"
  value       = var.avec_jenkins ? random_password.jenkins[0].result : ""
  sensitive   = true
}

output "cout_par_heure" {
  description = "Estimation du coût de la session (hors Load Balancer et disques créés par Kubernetes)"
  value       = format("%.3f $/h", 0.10 + var.nb_noeuds * 0.0416 + var.nb_noeuds * 0.005 + (var.avec_jenkins ? 0.0416 + 0.005 : 0))
}

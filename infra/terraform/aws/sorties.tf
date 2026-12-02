output "compte" {
  value = local.compte
}

output "cluster" {
  value = aws_eks_cluster.c.name
}

output "configurer_kubectl" {
  description = "Relier kubectl (sur le PC) au cluster"
  value       = "aws eks update-kubeconfig --name ${aws_eks_cluster.c.name} --region ${var.region}"
}

output "registre_ecr" {
  value = "${local.compte}.dkr.ecr.${var.region}.amazonaws.com"
}

output "jenkins" {
  value = {
    adresse      = "http://${aws_instance.jenkins.public_dns}:8080"
    mot_de_passe = "ssh -i labsuser.pem ec2-user@${aws_instance.jenkins.public_dns} 'sudo docker exec jenkins cat /var/jenkins_home/secrets/initialAdminPassword'"
  }
}

output "a_remplacer_dans_overlay_aws" {
  description = "Valeurs à mettre dans k8s/overlays/aws/kustomization.yaml"
  value       = {
    COMPTE           = local.compte
    CATALOGUE_BUCKET = module.services.bucket_fichiers
  }
}

output "services" {
  value = {
    files     = module.services.files_sqs
    audit     = module.services.table_audit
    incidents = module.services.table_incidents
    fichiers  = module.services.bucket_fichiers
    rapports  = module.services.bucket_rapports
    alertes   = module.services.topic_alertes
    lambdas   = module.services.lambdas
  }
}

output "etape_suivante" {
  value = var.adresse_lb == "" ? "Déployer Kubernetes, puis mettre adresse_lb dans terraform.tfvars et relancer terraform apply" : "Application : http://${var.adresse_lb}"
}

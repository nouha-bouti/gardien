# Cluster Amazon EKS + 2 nœuds t3.medium (un par zone) + modules complémentaires (couche SESSION).
# Rôle du cluster et des nœuds : LabRole (Learner Lab).
# Coût : 0,10 $/h pour le cluster + 2 x 0,0416 $/h pour les nœuds (≈ 0,19 $/h au total).

resource "aws_eks_cluster" "c" {
  name     = local.cluster
  version  = var.version_kubernetes
  role_arn = data.aws_iam_role.lab.arn

  vpc_config {
    subnet_ids              = local.socle.sous_reseaux
    endpoint_public_access  = true # kubectl depuis le PC et depuis l'EC2 Jenkins
    endpoint_private_access = true # les nœuds parlent au cluster sans sortir du VPC
  }

  access_config {
    authentication_mode = "API_AND_CONFIG_MAP"
    # la personne qui lance terraform apply (rôle voclabs) devient administratrice du cluster
    bootstrap_cluster_creator_admin_permissions = true
  }

  # STANDARD : à la fin du support standard, EKS met à jour le cluster
  # au lieu de basculer en support étendu (6 fois plus cher).
  upgrade_policy {
    support_type = "STANDARD"
  }
}

# Nœuds : IMDSv2 obligatoire, avec 2 « sauts » pour que les pods (api, worker) puissent
# obtenir les droits de LabRole (SQS, DynamoDB, S3) sans aucune clé.
resource "aws_launch_template" "noeuds" {
  name_prefix = "${var.projet}-noeud-"

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.projet}-noeud", Projet = var.projet }
  }
}

resource "aws_eks_node_group" "n" {
  cluster_name    = aws_eks_cluster.c.name
  node_group_name = "${var.projet}-noeuds"
  node_role_arn   = data.aws_iam_role.lab.arn
  subnet_ids      = local.socle.sous_reseaux
  ami_type        = "AL2023_x86_64_STANDARD"
  capacity_type   = "ON_DEMAND"
  instance_types  = [var.type_noeud]

  scaling_config {
    desired_size = var.nb_noeuds
    min_size     = var.nb_noeuds
    max_size     = var.nb_noeuds + 1
  }

  update_config {
    max_unavailable = 1 # mise à jour des nœuds un par un
  }

  launch_template {
    id      = aws_launch_template.noeuds.id
    version = aws_launch_template.noeuds.latest_version
  }

  lifecycle {
    ignore_changes = [scaling_config[0].desired_size]
  }
}

# Modules complémentaires gérés par AWS
#   ebs-csi : crée les disques EBS gp3 de PostgreSQL (StorageClass gp3 de l'overlay aws)
#   metrics-server : nécessaire au HPA (kubectl top, autoscaling)
resource "aws_eks_addon" "a" {
  for_each = toset(["vpc-cni", "kube-proxy", "coredns", "aws-ebs-csi-driver", "metrics-server"])

  cluster_name                = aws_eks_cluster.c.name
  addon_name                  = each.key
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  depends_on = [aws_eks_node_group.n] # coredns, ebs-csi et metrics-server ont besoin de nœuds
}

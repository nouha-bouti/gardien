# Serveur Jenkins (EC2), créé à chaque session par  bash scripts/aws-demarrer.sh.
# Teste, construit les images, les scanne, les pousse dans ECR et DÉPLOIE l'application sur EKS.
# Il surveille la branche var.branche_git (toutes les 2 minutes) : chaque push relance le pipeline.
# Ses droits AWS viennent de LabInstanceProfile (LabRole) : aucune clé dans Jenkins.
# Droits Kubernetes : voir k8s/overlays/aws-plateforme/jenkins-rbac.yaml.
# Configuré AUTOMATIQUEMENT (Jenkins Configuration as Code) : compte « admin » avec un mot de passe
# tiré au hasard (sortie jenkins_mot_de_passe), job « gardien » déjà créé : rien à cliquer.

resource "random_password" "jenkins" {
  count   = var.avec_jenkins ? 1 : 0
  length  = 20
  special = false
}

data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]
  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }
}

resource "aws_security_group" "jenkins" {
  count       = var.avec_jenkins ? 1 : 0
  name        = "${var.projet}-jenkins"
  description = "Jenkins : interface web et SSH depuis les adresses autorisees"
  vpc_id      = local.socle.vpc_id

  ingress {
    description = "Interface Jenkins"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = [var.acces_jenkins]
  }

  ingress {
    description = "SSH (cle vockey)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.acces_jenkins]
  }

  egress {
    description = "Sortie vers Internet (GitHub, ECR, EKS, Docker Hub)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Jenkins doit joindre l'API du cluster : avec l'accès privé activé, l'adresse de l'API
# pointe vers des IP privées protégées par le groupe de sécurité du cluster (port 443).
resource "aws_security_group_rule" "jenkins_vers_eks" {
  count                    = var.avec_jenkins ? 1 : 0
  type                     = "ingress"
  from_port                = 443
  to_port                  = 443
  protocol                 = "tcp"
  security_group_id        = aws_eks_cluster.c.vpc_config[0].cluster_security_group_id
  source_security_group_id = aws_security_group.jenkins[0].id
  description              = "Jenkins vers API du cluster EKS"
}

resource "aws_instance" "jenkins" {
  count                  = var.avec_jenkins ? 1 : 0
  ami                    = data.aws_ami.al2023.id
  instance_type          = var.type_jenkins
  subnet_id              = local.socle.sous_reseaux[0]
  vpc_security_group_ids = [aws_security_group.jenkins[0].id]
  iam_instance_profile   = "LabInstanceProfile"
  key_name               = var.cle_ssh != "" ? var.cle_ssh : null

  # Même image Jenkins que sur le PC (ci/jenkins), construite au premier démarrage
  user_data = templatefile("${path.module}/jenkins.sh.tftpl", {
    dockerfile   = file("${path.root}/../../../ci/jenkins/Dockerfile")
    plugins      = file("${path.root}/../../../ci/jenkins/plugins.txt")
    casc         = file("${path.module}/jenkins-casc.yaml")
    region       = var.region
    cluster      = local.cluster
    mot_de_passe = random_password.jenkins[0].result
    github_token = var.github_token
    depot_git    = var.depot_git
    branche_git  = var.branche_git
  })
  user_data_replace_on_change = true

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2 # le conteneur Jenkins doit joindre les droits de LabRole
  }

  root_block_device {
    volume_size = 30 # images Docker + base Trivy
    volume_type = "gp3"
  }

  tags = { Name = "${var.projet}-jenkins" }
}
# Serveur Jenkins (EC2) : construit les images, les scanne, les pousse dans ECR, met à jour EKS.
# Ses droits AWS viennent de LabInstanceProfile (LabRole) : aucune clé dans Jenkins.
# Droits Kubernetes : voir k8s/overlays/aws/jenkins-rbac.yaml.

data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]
  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }
}

resource "aws_security_group" "jenkins" {
  name        = "${var.projet}-jenkins"
  description = "Jenkins : interface web et SSH depuis les adresses autorisees"
  vpc_id      = aws_vpc.principal.id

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

resource "aws_instance" "jenkins" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = var.type_jenkins
  subnet_id              = aws_subnet.public[0].id
  vpc_security_group_ids = [aws_security_group.jenkins.id]
  iam_instance_profile   = "LabInstanceProfile"
  key_name               = var.cle_ssh != "" ? var.cle_ssh : null

  # Même image Jenkins que sur le PC (ci/jenkins), construite au premier démarrage
  user_data = templatefile("${path.module}/jenkins.sh.tftpl", {
    dockerfile = file("${path.root}/../../../ci/jenkins/Dockerfile")
    plugins    = file("${path.root}/../../../ci/jenkins/plugins.txt")
    region     = var.region
    cluster    = local.cluster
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

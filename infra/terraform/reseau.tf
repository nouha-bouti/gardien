# Réseau : un VPC avec
#   - 1 sous-réseau public  : l'EC2 (joignable seulement par CloudFront)
#   - 2 sous-réseaux privés : RDS (aucun accès depuis Internet)
# Pas de NAT Gateway (≈ 32 $/mois) : les Lambda sont hors du VPC et parlent à l'API par HTTPS.

resource "aws_vpc" "principal" {
  cidr_block           = "10.20.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags                 = { Name = "${var.projet}-vpc" }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.principal.id
  tags   = { Name = "${var.projet}-igw" }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.principal.id
  cidr_block              = "10.20.1.0/24"
  availability_zone       = data.aws_availability_zones.zones.names[0]
  map_public_ip_on_launch = true
  tags                    = { Name = "${var.projet}-public" }
}

resource "aws_subnet" "prive" {
  count             = 2 # RDS exige deux zones de disponibilité
  vpc_id            = aws_vpc.principal.id
  cidr_block        = "10.20.${11 + count.index}.0/24"
  availability_zone = data.aws_availability_zones.zones.names[count.index]
  tags              = { Name = "${var.projet}-prive-${count.index + 1}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.principal.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }
  tags = { Name = "${var.projet}-public" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Seul CloudFront peut joindre l'EC2 (liste d'adresses gérée par AWS). Pas de SSH :
# on administre le serveur avec AWS Systems Manager (Session Manager).
data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

resource "aws_security_group" "ec2" {
  name        = "${var.projet}-ec2"
  description = "API Gardien : HTTP depuis CloudFront uniquement"
  vpc_id      = aws_vpc.principal.id

  ingress {
    description     = "HTTP depuis CloudFront"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    prefix_list_ids = [data.aws_ec2_managed_prefix_list.cloudfront.id]
  }

  egress {
    description = "Sorties : API Gemini, AWS, mises a jour"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "rds" {
  name        = "${var.projet}-rds"
  description = "PostgreSQL : seulement depuis EC2"
  vpc_id      = aws_vpc.principal.id

  ingress {
    description     = "PostgreSQL depuis EC2"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.ec2.id]
  }
}

# Réseau (couche SOCLE, gratuit : VPC, sous-réseaux, Internet Gateway et tables de routage ne coûtent rien).
# Un VPC avec 2 sous-réseaux PUBLICS dans 2 zones.
# Pas de NAT Gateway (≈ 0,045 $/h + données) : les nœuds ont une IP publique et sortent
# directement par l'Internet Gateway. Les pods restent protégés par les security groups
# d'EKS : seul le Load Balancer du service « web » est ouvert à Internet.

resource "aws_vpc" "principal" {
  cidr_block           = "10.30.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags                 = { Name = "${var.projet}-vpc" }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.principal.id
  tags   = { Name = "${var.projet}-igw" }
}

resource "aws_subnet" "public" {
  count                   = length(var.zones)
  vpc_id                  = aws_vpc.principal.id
  cidr_block              = "10.30.${count.index + 1}.0/24"
  availability_zone       = var.zones[count.index]
  map_public_ip_on_launch = true
  tags                    = {
    Name                     = "${var.projet}-public-${count.index + 1}"
    "kubernetes.io/role/elb" = "1"      # le Load Balancer public va ici
    "kubernetes.io/cluster/${local.cluster}" = "shared"
  }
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
  count          = length(aws_subnet.public)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

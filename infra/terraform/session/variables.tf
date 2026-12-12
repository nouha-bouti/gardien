variable "region" {
  type    = string
  default = "us-east-1" # seule région du Learner Lab
}

variable "projet" {
  type    = string
  default = "gardien"
}

variable "etat_bucket" {
  description = "Bucket S3 de l'état Terraform (gardien-tfstate-<compte>), fourni par scripts/aws-demarrer.sh"
  type        = string
}

variable "version_kubernetes" {
  description = "Version EKS en support STANDARD (1.36 : jusqu'au 2 août 2027). Une version en support étendu coûte 0,60 $/h au lieu de 0,10 $/h."
  type        = string
  default     = "1.36"
}

# Choix des instances, d'après les besoins mesurés en local :
#   Gardien (api x2, worker x2, web x2, postgres) ≈ 1 Go ; monitoring (Prometheus, Grafana, ...) ≈ 1,5 Go ;
#   pods système EKS (vpc-cni, kube-proxy, coredns, ebs-csi, metrics-server) ≈ 0,5 Go.
#   2 x t3.medium = 4 vCPU / 8 Go et 2 x 17 pods : assez, avec de la marge pour le HPA (api jusqu'à 5).
#   t3.small (2 Go, 11 pods) serait trop juste ; t3.large doublerait le prix pour rien.
variable "type_noeud" {
  type    = string
  default = "t3.medium"
}

variable "nb_noeuds" {
  description = "Nombre de nœuds au départ (min) ; le maximum est nb_noeuds + 1"
  type        = number
  default     = 2
}

variable "avec_jenkins" {
  description = "Créer l'EC2 Jenkins. Toujours true avec scripts/aws-demarrer.sh : c'est Jenkins qui déploie l'application."
  type        = bool
  default     = true
}

# Jenkins + docker build + scan Trivy : 4 Go nécessaires (t3.small, 2 Go, manque de mémoire pendant les builds)
variable "type_jenkins" {
  type    = string
  default = "t3.medium"
}

variable "acces_jenkins" {
  description = "Adresses autorisées à ouvrir Jenkins (port 8080) et SSH : VOTRE_IP/32 (fourni par le script)"
  type        = string
  default     = "0.0.0.0/0"
}

variable "cle_ssh" {
  description = "Paire de clés EC2 (vockey existe dans le Learner Lab). Vide = pas de SSH."
  type        = string
  default     = "vockey"
}

variable "github_token" {
  description = "Jeton GitHub en lecture (dépôt privé) pour que Jenkins récupère le code. Vide = dépôt public."
  type        = string
  default     = ""
  sensitive   = true
}

variable "depot_git" {
  type    = string
  default = "https://github.com/nouha-bouti/gardien.git"
}

variable "branche_git" {
  description = "Branche surveillée par Jenkins : chaque push sur cette branche relance le pipeline. Fournie par scripts/aws-demarrer.sh (branche Git en cours)"
  type        = string
  default     = "main"
  validation {
    condition     = can(regex("^[A-Za-z0-9._/-]+$", var.branche_git))
    error_message = "Nom de branche invalide (lettres, chiffres, . _ / - seulement)."
  }
}

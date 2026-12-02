variable "region" {
  type    = string
  default = "us-east-1" # seule région du Learner Lab
}

variable "projet" {
  type    = string
  default = "gardien"
}

variable "zones" {
  description = "Deux zones de disponibilité (EKS en exige au moins deux)"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
}

variable "version_kubernetes" {
  description = "Version EKS en support STANDARD (1.36 : jusqu'au 2 août 2027). Une version en support étendu coûte 0,60 $/h au lieu de 0,10 $/h."
  type        = string
  default     = "1.36"
}

variable "type_noeud" {
  type    = string
  default = "t3.medium" # 2 vCPU, 4 Go : assez pour Gardien + monitoring
}

variable "nb_noeuds" {
  description = "Nombre de nœuds au départ (min) ; le maximum est nb_noeuds + 1"
  type        = number
  default     = 2
}

variable "type_jenkins" {
  type    = string
  default = "t3.medium" # Jenkins + docker build + Trivy : 4 Go conseillés
}

variable "acces_jenkins" {
  description = "Adresses autorisées à ouvrir Jenkins (port 8080) et SSH. Mettez VOTRE_IP/32 (curl ifconfig.me)."
  type        = string
  default     = "0.0.0.0/0"
}

variable "cle_ssh" {
  description = "Paire de clés EC2 (vockey existe dans le Learner Lab). Vide = pas de SSH."
  type        = string
  default     = "vockey"
}

variable "adresse_lb" {
  description = "Adresse du Load Balancer du service web (kubectl get svc web -n gardien), à remplir APRÈS le 1er déploiement"
  type        = string
  default     = ""
}

variable "interne_token" {
  description = "Même valeur que INTERNE_TOKEN dans .env (jeton API <-> Lambda)"
  type        = string
  sensitive   = true
}

variable "email_mode" {
  type    = string
  default = "console"
  validation {
    condition     = contains(["console", "smtp"], var.email_mode)
    error_message = "email_mode : console ou smtp (SES n'est pas disponible dans le Learner Lab)."
  }
}

variable "email_expediteur" {
  type    = string
  default = ""
}

variable "email_mot_de_passe" {
  type      = string
  default   = ""
  sensitive = true
}

variable "email_alertes" {
  description = "Adresse qui reçoit aussi les alertes SNS (vide = seulement la Lambda incident)"
  type        = string
  default     = ""
}

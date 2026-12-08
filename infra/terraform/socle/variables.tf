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

variable "interne_token" {
  description = "Même valeur que INTERNE_TOKEN dans .env (jeton API <-> Lambda)"
  type        = string
  sensitive   = true
}

variable "adresse_lb" {
  description = "Adresse du Load Balancer de la session en cours (remplie par scripts/aws-demarrer.sh)"
  type        = string
  default     = ""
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

# --- Budget ------------------------------------------------------------------------------------

variable "emails_budget" {
  description = "Adresses qui reçoivent les alertes de budget (confirmer l'abonnement dans l'email reçu)"
  type        = list(string)
  default     = ["nouha.bouti@univ-constantine2.dz", "ines.bouali@univ-constantine2.dz"]
}

variable "budget_total" {
  description = "Crédit du Learner Lab, en dollars"
  type        = number
  default     = 50
}

variable "palier_budget" {
  description = "Un email à chaque fois que ce montant (en dollars) est consommé"
  type        = number
  default     = 5
}

variable "deja_depense" {
  description = "Dollars déjà consommés AVANT la première installation (panneau du Learner Lab, « Used $ »)"
  type        = number
  default     = 0
}

variable "rappel_heures" {
  description = "Email de rappel si des ressources payantes tournent depuis ce nombre d'heures"
  type        = number
  default     = 4
}

variable "creer_budget_aws" {
  description = "Créer aussi des budgets AWS Budgets (souvent refusé dans le Learner Lab : laisser false)"
  type        = bool
  default     = false
}

variable "email_incidents" {
  description = "Adresse qui reçoit aussi les alertes d'incident (CPU, DLQ). Vide = seulement la Lambda incident."
  type        = string
  default     = ""
}

variable "email_manager" {
  description = "EMAIL_MANAGER du .env (passé par scripts/aws-demarrer.sh) : reçoit les validations par SNS si Gmail est injoignable"
  type        = string
  default     = ""
}

variable "region" {
  description = "Région AWS (eu-west-3 = Paris, la plus proche de l'Algérie ; us-east-1 pour AWS Academy)"
  type        = string
  default     = "eu-west-3"
}

variable "projet" {
  description = "Préfixe des noms de ressources"
  type        = string
  default     = "gardien"
}

# --- Personnes ---------------------------------------------------------------

variable "utilisateurs" {
  description = "Comptes de connexion (Cognito) et leur magasin : 1 = Constantine Centre, 2 = El Khroub"
  type        = map(number)
}

variable "email_validateur" {
  description = "Adresse qui reçoit les demandes de validation (QR code) et le rapport du soir"
  type        = string
}

variable "email_expediteur" {
  description = "Adresse qui envoie les emails (vérifiée dans Amazon SES)"
  type        = string
}

variable "email_alertes" {
  description = "Adresse qui reçoit les alarmes CloudWatch et les alertes de budget"
  type        = string
}

# --- Modèle IA -----------------------------------------------------------------

variable "gemini_api_key" {
  description = "Clé de l'API Gemini (Gemma 4) : aistudio.google.com/apikey"
  type        = string
  sensitive   = true
  default     = ""
}

variable "model_name" {
  type    = string
  default = "gemma-4-26b-a4b-it"
}

variable "mock" {
  description = "true = plan de secours sans modèle (démo sans clé API)"
  type        = bool
  default     = false
}

# --- Emails ----------------------------------------------------------------------

variable "email_mode" {
  description = "ses (Amazon SES) ou smtp (Gmail, si SES n'est pas disponible sur le compte)"
  type        = string
  default     = "ses"
  validation {
    condition     = contains(["ses", "smtp"], var.email_mode)
    error_message = "email_mode doit valoir ses ou smtp."
  }
}

variable "email_mot_de_passe" {
  description = "Mot de passe d'application Gmail (seulement si email_mode = smtp)"
  type        = string
  sensitive   = true
  default     = ""
}

# --- Tailles et budget -----------------------------------------------------------

variable "instance_type" {
  type    = string
  default = "t3.small"
}

variable "db_instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "budget_mensuel" {
  description = "Budget mensuel en dollars : alertes par email à 50 % et 90 %"
  type        = number
  default     = 40
}

variable "creer_budget" {
  description = "false si le compte n'autorise pas AWS Budgets (certains comptes d'école)"
  type        = bool
  default     = true
}

# --- CI/CD -------------------------------------------------------------------------

variable "github_repo" {
  description = "Dépôt GitHub autorisé à déployer, ex. InesBouali/gardien (vide = pas de rôle GitHub)"
  type        = string
  default     = ""
}

# --- Compte d'école (AWS Academy Learner Lab) ----------------------------------------

variable "role_existant" {
  description = "Nom d'un rôle IAM existant à utiliser au lieu d'en créer (Learner Lab : LabRole)"
  type        = string
  default     = ""
}

variable "profil_instance_existant" {
  description = "Profil d'instance existant pour l'EC2 (Learner Lab : LabInstanceProfile)"
  type        = string
  default     = ""
}

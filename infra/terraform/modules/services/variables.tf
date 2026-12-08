# Module « services » : tout ce que Gardien utilise AUTOUR du cluster Kubernetes.
#   SQS (missions, notifications + DLQ), DynamoDB (audit, incidents), S3 (fichiers, rapports),
#   5 Lambda, EventBridge, SNS, alarmes CloudWatch.
# Le même module sert pour le vrai AWS (racine ../../aws) et pour LocalStack (racine ../../local).

variable "projet" {
  description = "Préfixe des noms (gardien sur AWS ; gardien-tf sur LocalStack pour ne pas gêner init.sh)"
  type        = string
}

variable "suffixe_buckets" {
  description = "Les noms de buckets S3 sont uniques dans le monde : on ajoute le numéro de compte"
  type        = string
}

variable "role_lambda_arn" {
  description = "Rôle des Lambda (LabRole dans le Learner Lab : on ne peut pas créer de rôle IAM)"
  type        = string
}

variable "dossier_lambdas" {
  description = "Dossier des .zip construits par  python lambdas/build.py"
  type        = string
}

variable "api_url" {
  description = "Adresse de l'API vue par les Lambda, ex. http://<load-balancer>/api"
  type        = string
}

variable "interne_token" {
  description = "Jeton partagé entre l'API et les Lambda (même valeur que INTERNE_TOKEN du .env)"
  type        = string
  sensitive   = true
}

variable "email_mode" {
  description = "console (emails écrits dans les logs CloudWatch) ou smtp (Gmail)"
  type        = string
  default     = "console"
}

variable "email_expediteur" {
  type    = string
  default = ""
}

variable "email_mot_de_passe" {
  description = "Mot de passe d'application Gmail (seulement si email_mode = smtp)"
  type        = string
  default     = ""
  sensitive   = true
}

variable "email_alertes" {
  description = "Adresse abonnée aux alertes SNS (vide = pas d'email, seulement la Lambda incident)"
  type        = string
  default     = ""
}

variable "planifications" {
  description = "Créer les tâches planifiées EventBridge (expiration toutes les heures, rapport du soir)"
  type        = bool
  default     = true
}

variable "creer_buckets" {
  description = <<-EOT
    true  : Terraform crée les 2 buckets S3 et leur notification (LocalStack).
    false : ils sont créés par scripts/aws-demarrer.sh avec l'AWS CLI (Learner Lab) : une règle de
            l'organisation (SCP) interdit s3:GetBucketObjectLockConfiguration, que la ressource
            aws_s3_bucket lit à chaque fois. Terraform utilise alors seulement leurs noms.
  EOT
  type        = bool
  default     = true
}

variable "email_validation" {
  description = "Validateur (EMAIL_MANAGER) : abonné au topic SNS « validations », secours quand Gmail est injoignable. Vide = pas de topic."
  type        = string
  default     = ""
}

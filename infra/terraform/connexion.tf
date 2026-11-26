# Amazon Cognito : comptes des responsables de magasin, page de connexion hébergée par AWS

resource "random_string" "domaine" {
  length  = 6
  special = false
  upper   = false
}

resource "aws_cognito_user_pool" "utilisateurs" {
  name                     = "${var.projet}-utilisateurs"
  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]

  password_policy {
    minimum_length                   = 10
    require_lowercase                = true
    require_numbers                  = true
    require_uppercase                = true
    require_symbols                  = false
    temporary_password_validity_days = 7
  }

  # Personne ne peut créer de compte seul : c'est l'administrateur (Terraform) qui invite
  admin_create_user_config {
    allow_admin_create_user_only = true
    invite_message_template {
      email_subject = "Votre accès à Gardien"
      email_message = "Bonjour,<br><br>Votre compte Gardien est prêt.<br>Identifiant : {username}<br>Mot de passe provisoire : {####}<br><br>Connectez-vous ici : ${local.site_url}<br>Vous choisirez votre mot de passe à la première connexion."
      sms_message   = "Gardien : identifiant {username}, mot de passe provisoire {####}"
    }
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }
}

resource "aws_cognito_user_pool_domain" "connexion" {
  domain       = "${var.projet}-${random_string.domaine.result}"
  user_pool_id = aws_cognito_user_pool.utilisateurs.id
}

resource "aws_cognito_user_pool_client" "site" {
  name                                 = "${var.projet}-site"
  user_pool_id                         = aws_cognito_user_pool.utilisateurs.id
  generate_secret                      = false
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["implicit"]
  allowed_oauth_scopes                 = ["openid", "email"]
  supported_identity_providers         = ["COGNITO"]
  callback_urls                        = ["${local.site_url}/"]
  logout_urls                          = ["${local.site_url}/"]
  explicit_auth_flows                  = ["ALLOW_USER_SRP_AUTH", "ALLOW_REFRESH_TOKEN_AUTH"]
  id_token_validity                    = 8
  access_token_validity                = 8
  token_validity_units {
    id_token     = "hours"
    access_token = "hours"
  }
}

# Un compte par utilisateur : Cognito envoie le mot de passe provisoire par email
resource "aws_cognito_user" "u" {
  for_each     = var.utilisateurs
  user_pool_id = aws_cognito_user_pool.utilisateurs.id
  username     = lower(each.key)
  attributes = {
    email          = lower(each.key)
    email_verified = true
  }
  desired_delivery_mediums = ["EMAIL"]
}

# --- Amazon SES : adresses à vérifier (cliquer sur le lien reçu par email) ----------------
# Tant que le compte SES est en « sandbox », l'expéditeur ET le destinataire doivent être vérifiés.

resource "aws_ses_email_identity" "adresses" {
  for_each = var.email_mode == "ses" ? toset(distinct([lower(var.email_expediteur), lower(var.email_validateur)])) : toset([])
  email    = each.value
}

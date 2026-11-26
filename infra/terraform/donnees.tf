# Base de données PostgreSQL (Amazon RDS) et secrets (AWS Secrets Manager)

resource "random_password" "db" {
  length  = 24
  special = false
}

resource "random_password" "interne" {
  length  = 40
  special = false
}

resource "random_password" "origine" {
  length  = 40
  special = false
}

resource "aws_db_subnet_group" "rds" {
  name       = "${var.projet}-rds"
  subnet_ids = aws_subnet.prive[*].id
}

resource "aws_db_instance" "postgres" {
  identifier              = "${var.projet}-db"
  engine                  = "postgres"
  engine_version          = "16"
  instance_class          = var.db_instance_class
  allocated_storage       = 20
  storage_type            = "gp3"
  storage_encrypted       = true
  db_name                 = "gardien"
  username                = "gardien"
  password                = random_password.db.result
  db_subnet_group_name    = aws_db_subnet_group.rds.name
  vpc_security_group_ids  = [aws_security_group.rds.id]
  publicly_accessible     = false
  multi_az                = false
  backup_retention_period = 1
  skip_final_snapshot     = true # projet étudiant : destroy sans sauvegarde finale
  deletion_protection     = false
  apply_immediately       = true
}

# Un seul secret JSON, lu par l'EC2 et les Lambda grâce à leur rôle IAM
resource "aws_secretsmanager_secret" "app" {
  name                    = "${var.projet}/app"
  recovery_window_in_days = 0 # suppression immédiate au destroy
}

resource "aws_secretsmanager_secret_version" "app" {
  secret_id = aws_secretsmanager_secret.app.id
  secret_string = jsonencode({
    API_KEY            = var.gemini_api_key
    DB_PASSWORD        = random_password.db.result
    INTERNE_TOKEN      = random_password.interne.result
    ORIGIN_SECRET      = random_password.origine.result
    EMAIL_EXPEDITEUR   = var.email_expediteur
    EMAIL_MOT_DE_PASSE = var.email_mot_de_passe
  })
}

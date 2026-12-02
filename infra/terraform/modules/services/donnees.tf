# DynamoDB et S3

# Journal d'audit de l'application (écrit par l'api et le worker : backend/audit.py)
resource "aws_dynamodb_table" "audit" {
  name         = "${var.projet}-audit"
  billing_mode = "PAY_PER_REQUEST" # on paie à la requête : presque 0 $ pour un projet
  hash_key     = "magasin"
  range_key    = "horodatage"

  attribute {
    name = "magasin"
    type = "S"
  }
  attribute {
    name = "horodatage"
    type = "S"
  }

  ttl { # les lignes s'effacent seules après 90 jours
    attribute_name = "expire_le"
    enabled        = true
  }
}

# Incidents écrits par la Lambda « incident »
resource "aws_dynamodb_table" "incidents" {
  name         = "${var.projet}-incidents"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }
}

# fichiers : CSV de catalogue déposés (-> Lambda import_catalogue), PDF du soir, QR codes
# rapports : rapports JSON des incidents
resource "aws_s3_bucket" "b" {
  for_each      = toset(["fichiers", "rapports"])
  bucket        = "${var.projet}-${each.key}-${var.suffixe_buckets}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "b" {
  for_each                = aws_s3_bucket.b
  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "b" {
  for_each = aws_s3_bucket.b
  bucket   = each.value.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "rapports" {
  bucket = aws_s3_bucket.b["rapports"].id
  rule {
    id     = "effacer-apres-90-jours"
    status = "Enabled"
    filter {}
    expiration { days = 90 }
  }
}

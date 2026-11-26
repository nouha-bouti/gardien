# Les pages (S3 privé) derrière CloudFront, qui envoie aussi /api/* vers l'EC2.
# CloudFront donne le HTTPS gratuitement (adresse *.cloudfront.net), sans nom de domaine.

resource "aws_s3_bucket" "site" {
  bucket        = "${var.projet}-site-${local.suffixe}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "site" {
  bucket                  = aws_s3_bucket.site.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_cloudfront_origin_access_control" "site" {
  name                              = "${var.projet}-site"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# Seul CloudFront (cette distribution) peut lire le bucket
resource "aws_s3_bucket_policy" "site" {
  bucket = aws_s3_bucket.site.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = "${aws_s3_bucket.site.arn}/*"
      Condition = { StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.site.arn } }
    }]
  })
}

data "aws_cloudfront_cache_policy" "optimise" { name = "Managed-CachingOptimized" }
data "aws_cloudfront_cache_policy" "sans_cache" { name = "Managed-CachingDisabled" }
data "aws_cloudfront_origin_request_policy" "tout_sauf_host" { name = "Managed-AllViewerExceptHostHeader" }
data "aws_cloudfront_response_headers_policy" "securite" { name = "Managed-SecurityHeadersPolicy" }

resource "aws_cloudfront_distribution" "site" {
  enabled             = true
  comment             = "Gardien"
  default_root_object = "index.html"
  price_class         = "PriceClass_100" # Europe + Amérique du Nord : le moins cher
  http_version        = "http2and3"

  origin {
    origin_id                = "site"
    domain_name              = aws_s3_bucket.site.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.site.id
  }

  origin {
    origin_id   = "api"
    domain_name = aws_eip.api.public_dns
    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only"
      origin_ssl_protocols   = ["TLSv1.2"]
      origin_read_timeout    = 60
    }
    # Preuve que la requête vient bien de CloudFront (vérifiée par l'API)
    custom_header {
      name  = "X-Origin-Secret"
      value = random_password.origine.result
    }
  }

  default_cache_behavior {
    target_origin_id           = "site"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.optimise.id
    response_headers_policy_id = data.aws_cloudfront_response_headers_policy.securite.id
  }

  ordered_cache_behavior {
    path_pattern             = "/api/*"
    target_origin_id         = "api"
    viewer_protocol_policy   = "https-only"
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    compress                 = true
    cache_policy_id          = data.aws_cloudfront_cache_policy.sans_cache.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.tout_sauf_host.id
  }

  restrictions {
    geo_restriction { restriction_type = "none" }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

# Les pages : envoyées par Terraform au premier déploiement, puis par GitHub Actions
resource "aws_s3_object" "pages" {
  for_each     = { for f in fileset("${path.module}/../../frontend", "*") : f => f if f != "config.js" }
  bucket       = aws_s3_bucket.site.id
  key          = each.value
  source       = "${path.module}/../../frontend/${each.value}"
  etag         = filemd5("${path.module}/../../frontend/${each.value}")
  content_type = endswith(each.value, ".html") ? "text/html; charset=utf-8" : "application/javascript"
}

# config.js de production : connexion Amazon Cognito
resource "aws_s3_object" "config" {
  bucket        = aws_s3_bucket.site.id
  key           = "config.js"
  content_type  = "application/javascript"
  cache_control = "no-cache"
  content       = <<-JS
    // Généré par Terraform : ne pas modifier à la main
    window.GARDIEN = {
      api: "/api",
      auth: "cognito",
      cognitoDomain: "https://${aws_cognito_user_pool_domain.connexion.domain}.auth.${var.region}.amazoncognito.com",
      clientId: "${aws_cognito_user_pool_client.site.id}",
      redirect: "${local.site_url}/"
    };
  JS
}

# --- Bucket des fichiers : catalogues CSV déposés, QR codes, rapports PDF ---------------

resource "aws_s3_bucket" "fichiers" {
  bucket        = "${var.projet}-fichiers-${local.suffixe}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "fichiers" {
  bucket                  = aws_s3_bucket.fichiers.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Le navigateur dépose le CSV directement dans S3 (lien pré-signé par l'API)
resource "aws_s3_bucket_cors_configuration" "fichiers" {
  bucket = aws_s3_bucket.fichiers.id
  cors_rule {
    allowed_methods = ["PUT"]
    allowed_origins = [local.site_url]
    allowed_headers = ["Content-Type"]
    max_age_seconds = 3000
  }
}

# Nettoyage automatique : stockage presque gratuit
resource "aws_s3_bucket_lifecycle_configuration" "fichiers" {
  bucket = aws_s3_bucket.fichiers.id
  rule {
    id     = "qr-30-jours"
    status = "Enabled"
    filter { prefix = "qr/" }
    expiration { days = 30 }
  }
  rule {
    id     = "catalogues-90-jours"
    status = "Enabled"
    filter { prefix = "magasin-" }
    expiration { days = 90 }
  }
  rule {
    id     = "rapports-1-an"
    status = "Enabled"
    filter { prefix = "rapports/" }
    expiration { days = 365 }
  }
}

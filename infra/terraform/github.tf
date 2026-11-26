# GitHub Actions déploie sans aucune clé AWS : connexion OIDC (jeton temporaire),
# limitée à la branche main de votre dépôt.

locals {
  creer_github = var.github_repo != "" && !local.role_lab
}

resource "aws_iam_openid_connect_provider" "github" {
  count           = local.creer_github ? 1 : 0
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1", "1c58a3a8518e8759bf075b76b750d4f2df264fcd"]
}

resource "aws_iam_role" "github" {
  count = local.creer_github ? 1 : 0
  name  = "${var.projet}-github-deploiement"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github[0].arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:${var.github_repo}:ref:refs/heads/main"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "github" {
  count = local.creer_github ? 1 : 0
  name  = "deploiement"
  role  = aws_iam_role.github[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "Connexion", Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = "*" },
      { Sid = "PousserImage", Effect = "Allow", Resource = aws_ecr_repository.backend.arn,
        Action = ["ecr:BatchCheckLayerAvailability", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload", "ecr:PutImage", "ecr:BatchGetImage"] },
      { Sid = "Pages", Effect = "Allow", Action = ["s3:ListBucket", "s3:PutObject", "s3:DeleteObject"],
      Resource = [aws_s3_bucket.site.arn, "${aws_s3_bucket.site.arn}/*"] },
      { Sid = "Cache", Effect = "Allow", Action = ["cloudfront:CreateInvalidation"], Resource = aws_cloudfront_distribution.site.arn },
      { Sid = "Lambdas", Effect = "Allow", Action = ["lambda:UpdateFunctionCode", "lambda:GetFunction"],
      Resource = [for f in aws_lambda_function.f : f.arn] },
      { Sid = "RedemarrerServeur", Effect = "Allow", Action = ["ssm:SendCommand"],
      Resource = [aws_instance.api.arn, "arn:aws:ssm:${var.region}::document/AWS-RunShellScript"] },
      { Sid = "SuivreCommande", Effect = "Allow", Action = ["ssm:GetCommandInvocation", "ssm:ListCommandInvocations"], Resource = "*" },
    ]
  })
}

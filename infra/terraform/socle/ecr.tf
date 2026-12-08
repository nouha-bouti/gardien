# Deux dépôts d'images Docker privés (couche SOCLE : quelques centimes par mois, les images restent
# entre les sessions). scripts/aws-demarrer.sh y pousse une version par commit, Jenkins une par build (« 12-a1b2c3d »).

resource "aws_ecr_repository" "r" {
  for_each             = toset(["gardien-backend", "gardien-web"])
  name                 = each.key
  image_tag_mutability = "IMMUTABLE" # une version publiée ne change plus
  force_delete         = true        # terraform destroy supprime aussi les images

  image_scanning_configuration {
    scan_on_push = true # second scan de sécurité, côté AWS
  }
}

resource "aws_ecr_lifecycle_policy" "r" {
  for_each   = aws_ecr_repository.r
  repository = each.value.name
  policy     = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Garder les 10 dernieres images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 10 }
      action       = { type = "expire" }
    }]
  })
}

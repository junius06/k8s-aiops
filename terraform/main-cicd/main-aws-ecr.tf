locals {
  ecr_specs = {
    for f in fileset("${path.module}/aws-ecr", "*.yaml") :
    trimsuffix(f, ".yaml") => yamldecode(templatefile("${path.module}/aws-ecr/${f}", {
      project_name = var.project_name
      env          = var.env
      region       = var.region
    }))
  }
}

resource "aws_ecr_repository" "build" {
  for_each = { for key, spec in local.ecr_specs : key => spec if spec.create }

  name                 = each.value.repository_name
  image_tag_mutability = try(each.value.image_tag_mutability, "MUTABLE")
  force_delete         = false
  tags                 = try(each.value.tags, {})

  image_scanning_configuration {
    scan_on_push = try(each.value.scan_on_push, true)
  }
}

output "ecr_repository_urls" {
  value = { for key, repo in aws_ecr_repository.build : key => repo.repository_url }
}

# 프로젝트를 잠시 비활성화해도 이미지 저장소는 유지한다.
resource "aws_ecr_repository" "build" {
  for_each = { for key, spec in local.build_files : key => spec if try(spec.ecr.create, false) }

  name                 = each.value.build_name
  image_tag_mutability = try(each.value.ecr.image_tag_mutability, "IMMUTABLE")
  force_delete         = false
  tags                 = { for tag in try(each.value.tags, []) : tag.key => tag.value }

  image_scanning_configuration {
    scan_on_push = try(each.value.ecr.scan_on_push, true)
  }
}

output "ecr_repository_urls" {
  value = { for key, repo in aws_ecr_repository.build : key => repo.repository_url }
}

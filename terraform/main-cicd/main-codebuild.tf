data "aws_ecr_repository" "existing" {
  for_each = { for k, c in local.existing_ecr : k => c if try(c.ecr_repository_uri, "") == "" }
  name     = each.value.repository
}

moved {
  from = module.codebuild
  to   = module.codebuild["buildspec"]
}
moved {
  from = module.codebuild["module01.complete"]
  to   = module.codebuild["values"]
}

moved {
  from = module.codebuild["buildspec"]
  to   = module.codebuild["ec2-package"]
}

module "codebuild" {
  source   = "../modules/terraform-aws-global-codebuild"
  for_each = local.projects
  project  = each.value
  push_repository = contains(keys(aws_ecr_repository.build), each.key) ? {
    arn = aws_ecr_repository.build[each.key].arn
    url = aws_ecr_repository.build[each.key].repository_url
  } : null
  artifact_bucket_arn  = try(module.artifact_store[0].arn, null)
  artifact_bucket_name = try(module.artifact_store[0].name, null)
}

data "aws_codestarconnections_connection" "github" {
  for_each = toset(flatten([
    for p in local.codebuilds : [
      for s in p.sources : s.credentials.codeconnections.key
      if try(s.credentials.override && s.credentials.type == "CODECONNECTIONS" && !can(s.credentials.codeconnections.arn) && !can(s.credentials.resource), false)
    ]
  ]))
  name = each.key
}

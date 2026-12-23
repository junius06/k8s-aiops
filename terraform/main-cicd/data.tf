################
# Code Build
################
data "aws_ecr_repository" "existing" {
  for_each = { for k, c in local.existing_ecr : k => c if try(c.ecr_repository_uri, "") == "" }
  name     = each.value.repository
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

################
# Code Deploy
################
data "aws_eks_clusters" "available" {
  count = local.release_config.enabled == "auto" ? 1 : 0
}
# 일반 브랜치 빌드와 별개로 정식 Git 태그마다 파이프라인을 한 번 시작한다.
module "release_trigger" {
  for_each             = local.codepipelines
  source               = "../modules/terraform-aws-global-codebuild"
  artifact_bucket_name = null
  artifact_bucket_arn  = null
  pipeline_start_arn   = module.codepipeline[each.key].arn
  project = {
    build_name = "${each.value.project_name}-trigger"
    sources = { source1 = {
      source_provider = "GITHUB"
      repository      = "https://github.com/${local.pipeline_sources[each.key].repository}.git"
      credentials     = { type = "CODECONNECTIONS", resource = local.pipeline_sources[each.key].connection }
      git_clone_depth = 1
    } }
    webhook = {
      enabled       = true
      filter_groups = [{ events = ["PUSH"], filters = [{ type = "HEAD_REF", pattern = local.release_tag_pattern }] }]
    }
    ec2                   = { image = each.value.package.image, compute_type = each.value.package.compute_type }
    environment_variables = [{ name = "PIPELINE_NAME", value = module.codepipeline[each.key].name }]
    buildspec             = file("${path.module}/codebuild/buildspec/release-trigger.yaml")
  }
}

module "package" {
  for_each             = local.codepipelines
  source               = "../modules/terraform-aws-global-codebuild"
  artifact_bucket_name = module.artifact_store[0].name
  artifact_bucket_arn  = module.artifact_store[0].arn
  release_permissions = {
    projects     = [for k, spec in local.release_projects : module.codebuild[k].arn]
    repositories = [for k, spec in local.release_projects : aws_ecr_repository.build[k].arn]
  }
  project = {
    build_name    = each.value.package.name
    build_timeout = 120
    sources       = { source1 = { source_provider = "CODEPIPELINE" } }
    artifacts     = { type = "CODEPIPELINE" }
    ec2           = { image = each.value.package.image, compute_type = each.value.package.compute_type }
    buildspec = yamlencode({
      version = "0.2"
      phases = {
        build = {
          commands = [
            "set -eu",
            "mkdir bundle",
            "echo '${base64encode(local.release_target)}' | base64 -d > bundle/target.txt",
            "echo '${base64encode(jsonencode(local.release_projects))}' | base64 -d > /tmp/projects.json",
            "echo '${filebase64("${path.module}/codepipeline/package.py")}' | base64 -d > /tmp/package.py",
            "python3 -m pip install --quiet PyYAML==6.0.2",
            "python3 -I /tmp/package.py"
          ]
        }
      }
      artifacts = { base-directory = "bundle", files = ["**/*"] }
    })
  }
}

locals {
  batch_enabled     = local.p.batch.enable || local.hook.build_type == "batch"
  create_batch_role = local.batch_enabled && local.p.batch.service_role.create
  batch_role        = local.create_batch_role ? aws_iam_role.batch[0].arn : try(coalesce(local.p.batch.service_role.role_arn, local.hook.batch_service_role), null)
}
resource "aws_iam_role" "batch" {
  count              = local.create_batch_role ? 1 : 0
  name               = coalesce(local.p.batch.service_role.role_name, "${local.p.build_name}-batch")
  assume_role_policy = data.aws_iam_policy_document.assume.json
  tags               = local.tags
}
resource "aws_iam_role_policy" "batch" {
  count = local.create_batch_role ? 1 : 0
  role  = aws_iam_role.batch[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["codebuild:StartBuild", "codebuild:StopBuild", "codebuild:RetryBuild"]
      Resource = aws_codebuild_project.this.arn
    }]
  })
}

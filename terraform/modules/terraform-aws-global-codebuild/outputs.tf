output "name" { value = aws_codebuild_project.this.name }
output "arn" { value = aws_codebuild_project.this.arn }
output "payload_url" { value = one(aws_codebuild_webhook.this[*].payload_url) }

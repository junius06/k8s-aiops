output "cw_log_group" {
  description = "생성된 CloudWatch Log Group 리소스 맵"
  value       = aws_cloudwatch_log_group.this
}

output "cw_log_resource_policy" {
  description = "생성된 CloudWatch Log Resource Policy 리소스 맵"
  value       = aws_cloudwatch_log_resource_policy.this
}

output "cw_log_subscription_filter" {
  description = "생성된 CloudWatch Log Subscription Filter 리소스 맵"
  value       = aws_cloudwatch_log_subscription_filter.this
}

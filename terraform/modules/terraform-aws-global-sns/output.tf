output "sns_topic" {
  description = "생성된 SNS Topic 리소스 맵"
  value       = aws_sns_topic.this
}

output "sns_topic_subscription" {
  description = "생성된 SNS Topic Subscription 리소스 맵"
  value       = aws_sns_topic_subscription.this
}

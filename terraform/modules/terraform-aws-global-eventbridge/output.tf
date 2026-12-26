output "eventbridge_rule" {
  description = "생성된 EventBridge Rule 리소스 맵"
  value       = aws_cloudwatch_event_rule.this
}

output "eventbridge_target" {
  description = "생성된 EventBridge Target 리소스 맵"
  value       = aws_cloudwatch_event_target.this
}

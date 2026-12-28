output "cw_alarm" {
  description = "생성된 CloudWatch Metric Alarm 리소스 맵"
  value       = aws_cloudwatch_metric_alarm.this
}

output "cw_log_metric_filter" {
  description = "생성된 CloudWatch Log Metric Filter 리소스 맵"
  value       = aws_cloudwatch_log_metric_filter.this
}

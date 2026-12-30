##################################
# Lambda Function (SNS -> Slack)
##################################
variable "lambda_info" {
  type = map(object({
    lambda_function_name          = string
    lambda_function_role_arn      = string
    lambda_function_runtime       = string
    lambda_function_architectures = string
    lambda_function_handler       = string
    lambda_function_timeout       = number
    lambda_function_tags          = map(string)
    lambda_function_env_var       = map(string)
    lambda_function_log_format    = string
    lambda_function_log_group     = string
    sns_topic_arn                 = string
  }))
}

variable "sensitive_env_vars" {
  description = "Lambda 환경 변수에 별도로 병합할 민감(sensitive) 변수 맵"
  type        = map(string)
  default     = {}
  sensitive   = true
}

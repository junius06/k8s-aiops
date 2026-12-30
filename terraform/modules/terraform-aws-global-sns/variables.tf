variable "sns_info" {
  type = map(object({
    sns_name = string
    sns_tags = map(string)
    # sns_access_policy   = any
    # sns_delivery_policy = any
  }))
}
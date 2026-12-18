variable "region" {
  type    = string
  default = "ap-northeast-2"
}
variable "project_name" { type = string }

variable "repository" {
  type = object({
    name           = string
    url            = optional(string)
    branch         = optional(string, "main")
    connection_arn = string
    buildspec      = optional(string, "buildspec.yml")
  })
  validation {
    condition     = can(regex("^[^/ ]+/[^/ ]+$", var.repository.name))
    error_message = "repository.name에는 owner/repo 형식을 사용하세요."
  }
}

variable "artifact_bucket_name" {
  type    = string
  default = null
}
variable "deployment_tag_key" {
  type    = string
  default = "CodeDeploy"
}
variable "deployment_tag_value" {
  type    = string
  default = null
}
variable "tags" {
  type    = map(string)
  default = {}
}

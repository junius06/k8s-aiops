variable "aws_region" {
  type        = string
  description = "AWS 리전"
  default     = "ap-northeast-2"
}
variable "project_name" {
  type        = string
  description = "리소스 이름 접두사"
}
variable "artifact_bucket_name" {
  type        = string
  description = "전역적으로 고유한 아티팩트 버킷 이름"
}
variable "connection_arn" {
  type        = string
  description = "인증 완료된 AWS CodeConnections 연결 ARN"
}
variable "repository_id" {
  type        = string
  description = "소스 저장소의 소유자/저장소 이름 (대소문자 구분)"
}
variable "branch_name" {
  type    = string
  default = "main"
}
variable "deployment_tag_key" {
  type        = string
  description = "배포 대상 EC2 태그 키"
}
variable "deployment_tag_value" {
  type        = string
  description = "배포 대상 EC2 태그 값"
}
variable "tags" {
  type    = map(string)
  default = {}
}

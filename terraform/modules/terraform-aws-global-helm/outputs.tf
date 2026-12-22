output "release" {
  description = "배포된 Helm 릴리즈 정보"
  value = {
    name      = helm_release.this.name
    namespace = helm_release.this.namespace
    status    = helm_release.this.status
    version   = helm_release.this.version
  }
}

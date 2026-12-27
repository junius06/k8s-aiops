# Shared by the KEDA ScaledObjects and the application releases.
resource "kubernetes_namespace_v1" "application" {
  metadata {
    name = "application"
  }
}

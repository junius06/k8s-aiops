# Helm owns the Ingress. Discover it without failing before the first release.
data "kubernetes_resources" "frontend" {
  count          = local.release.enabled && var.env == "dev" && var.region == "ap-northeast-2" ? 1 : 0
  api_version    = "networking.k8s.io/v1"
  kind           = "Ingress"
  namespace      = one(local.service_namespaces)
  field_selector = "metadata.name=frontend"
}

locals {
  frontend_ingress     = try(data.kubernetes_resources.frontend[0].objects[0], null)
  frontend_host        = try(local.frontend_ingress.status.loadBalancer.ingress[0].hostname, "")
  frontend_annotations = try(local.frontend_ingress.metadata.annotations, {})
  frontend_live_arn    = try(local.frontend_annotations["alb.ingress.kubernetes.io/certificate-arn"], "")
  # Keep ownership across plans without adopting certificates installed by others.
  frontend_owned_arn   = try(local.frontend_annotations["aiops.dev/terraform-certificate-arn"], "")
  frontend_generate    = var.frontend_certificate_arn == "" && (local.frontend_live_arn == "" || local.frontend_live_arn == local.frontend_owned_arn)
  frontend_tls         = local.frontend_host != "" && local.frontend_host != null
  frontend_self_signed = local.frontend_tls && local.frontend_generate
  frontend_key_version = parseint(substr(sha256(coalesce(local.frontend_host, "pending")), 0, 10), 16)
}

ephemeral "tls_private_key" "frontend" {
  count     = local.frontend_self_signed ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "frontend" {
  count                      = local.frontend_self_signed ? 1 : 0
  private_key_pem_wo         = ephemeral.tls_private_key.frontend[0].private_key_pem
  private_key_pem_wo_version = local.frontend_key_version
  subject {
    common_name = local.frontend_alb
  }
  dns_names             = [local.frontend_host]
  validity_period_hours = 8760
  early_renewal_hours   = 720
  allowed_uses          = ["digital_signature", "key_encipherment", "server_auth"]

  lifecycle {
    precondition {
      condition     = can(regex("^${local.frontend_alb}-[0-9]+[.]${var.region}[.]elb[.]amazonaws[.]com$", local.frontend_host))
      error_message = "Unexpected frontend ALB hostname."
    }
  }
}

resource "aws_acm_certificate" "frontend" {
  count                  = local.frontend_self_signed ? 1 : 0
  certificate_body       = tls_self_signed_cert.frontend[0].cert_pem
  private_key_wo         = ephemeral.tls_private_key.frontend[0].private_key_pem
  private_key_wo_version = parseint(substr(sha256(tls_self_signed_cert.frontend[0].cert_pem), 0, 10), 16)
  # The existing start/stop workflow discovers dev certificates by these tags.
  tags = {
    Name      = "dev-${var.project}-frontend-self-signed"
    ManagedBy = "eks-lifecycle"
  }
  lifecycle {
    create_before_destroy = true
  }
}

resource "kubernetes_annotations" "frontend_https" {
  count       = local.frontend_tls ? 1 : 0
  api_version = "networking.k8s.io/v1"
  kind        = "Ingress"
  force       = true
  metadata {
    name      = "frontend"
    namespace = one(local.service_namespaces)
  }
  annotations = merge({
    "alb.ingress.kubernetes.io/listen-ports"    = jsonencode([{ HTTPS = 443 }])
    "alb.ingress.kubernetes.io/certificate-arn" = local.frontend_self_signed ? aws_acm_certificate.frontend[0].arn : coalesce(var.frontend_certificate_arn, local.frontend_live_arn)
    }, local.frontend_self_signed ? {
    "aiops.dev/terraform-certificate-arn" = aws_acm_certificate.frontend[0].arn
  } : {})
}

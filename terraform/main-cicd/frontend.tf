variable "frontend_certificate_arn" {
  type    = string
  default = ""
}

locals {
  frontend_prefix = "${var.env}-${var.project}-${var.region_name}"
  frontend_alb    = "${local.frontend_prefix}-alb-ext-frontend"
  frontend_tg     = "${local.frontend_prefix}-tg-frontend"
  frontend_settings = local.release.enabled ? {
    loadBalancerName = local.frontend_alb
    certificateArn   = var.frontend_certificate_arn
    targetGroupArn   = aws_lb_target_group.frontend[0].arn
    securityGroups   = [data.aws_security_group.frontend[0].id]
  } : null
  frontend_template = fileexists("${path.module}/frontend-ingress.yaml") ? (
    "${path.module}/frontend-ingress.yaml"
  ) : "${path.module}/../../helm-charts/frontend/templates/ingress.yaml"
}

# The controller creates the ALB. Its automatically generated target group names
# cannot be customized, so bind the Service to a Terraform-owned IP target group.
resource "aws_lb_target_group" "frontend" {
  count       = local.release.enabled ? 1 : 0
  name        = local.frontend_tg
  vpc_id      = data.aws_eks_cluster.deployment[0].vpc_config[0].vpc_id
  target_type = "ip"
  protocol    = "HTTP"
  port        = 8080

  health_check {
    path                = "/_healthz"
    matcher             = "200"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
  lifecycle {
    precondition {
      condition     = length(local.frontend_alb) <= 32
      error_message = "Frontend ALB name exceeds 32 characters: ${local.frontend_alb}"
    }
  }
}

data "aws_security_group" "frontend" {
  count  = local.release.enabled ? 1 : 0
  vpc_id = data.aws_eks_cluster.deployment[0].vpc_config[0].vpc_id
  tags   = { Name = "${local.frontend_prefix}-sg-alb" }
}

# AmazonEKSEditPolicy does not cover the controller's custom resources.
resource "kubernetes_namespace_v1" "application" {
  count = local.release.enabled ? 1 : 0
  metadata {
    name = one(local.service_namespaces)
  }
}

resource "kubernetes_role_v1" "frontend_binding" {
  count = local.release.enabled ? 1 : 0
  metadata {
    name      = "frontend-target-binding"
    namespace = kubernetes_namespace_v1.application[0].metadata[0].name
  }
  rule {
    api_groups = ["elbv2.k8s.aws"]
    resources  = ["targetgroupbindings"]
    verbs      = ["create", "get", "list", "watch", "update", "patch", "delete"]
  }
}

resource "kubernetes_role_binding_v1" "frontend_binding" {
  count = local.release.enabled ? 1 : 0
  metadata {
    name      = "frontend-target-binding"
    namespace = kubernetes_namespace_v1.application[0].metadata[0].name
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.frontend_binding[0].metadata[0].name
  }
  subject {
    kind      = "Group"
    name      = local.release.namespace_group
    api_group = "rbac.authorization.k8s.io"
  }
}

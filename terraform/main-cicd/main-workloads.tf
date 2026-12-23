locals {
  workload_permissions = {
    for service, permission in local.release.workloads :
    service => permission if local.release.enabled && permission.enabled
  }
}

resource "aws_iam_role" "workload" {
  for_each = local.workload_permissions
  name     = "${var.project}-${var.env}-${var.region_name}-${each.key}-pod"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Condition = {
        StringEquals = {
          "aws:RequestTag/eks-cluster-name"           = local.release.eks.cluster
          "aws:RequestTag/kubernetes-namespace"       = one(local.service_namespaces)
          "aws:RequestTag/kubernetes-service-account" = each.key
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "workload" {
  for_each = local.workload_permissions
  role     = aws_iam_role.workload[each.key].id
  name     = each.key
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = each.value.action, Resource = each.value.resources }]
  })
  lifecycle {
    precondition {
      condition     = length(each.value.resources) > 0
      error_message = "workloads.${each.key}.resources에 접근할 AWS 리소스 ARN을 지정하세요."
    }
  }
}

resource "aws_eks_pod_identity_association" "workload" {
  for_each        = local.workload_permissions
  cluster_name    = local.release.eks.cluster
  namespace       = one(local.service_namespaces)
  service_account = each.key
  role_arn        = aws_iam_role.workload[each.key].arn
  depends_on      = [aws_iam_role_policy.workload]
}

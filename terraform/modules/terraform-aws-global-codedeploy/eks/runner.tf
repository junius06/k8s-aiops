data "aws_eks_cluster" "target" {
  count = var.config.enabled ? 1 : 0
  name  = local.eks.cluster
}
data "aws_ssm_parameter" "ami" {
  count = var.config.enabled ? 1 : 0
  name  = local.runner.ami_parameter
}
data "aws_subnet" "runner" {
  count = var.config.enabled ? 1 : 0

  vpc_id = data.aws_eks_cluster.target[0].vpc_config[0].vpc_id
  tags   = { Name = local.runner.subnet_name }
}
resource "aws_iam_role" "runner" {
  count = var.config.enabled ? 1 : 0

  name = "${local.app.name}-runner"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}
resource "aws_iam_role_policy" "runner" {
  count = var.config.enabled ? 1 : 0

  role = aws_iam_role.runner[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["s3:GetObject", "s3:GetObjectVersion"], Resource = [for name in var.pipeline_names : "${var.bucket_arn}/${name}/*"] },
      { Effect = "Allow", Action = ["eks:DescribeCluster"], Resource = data.aws_eks_cluster.target[0].arn }
    ]
  })
}
resource "aws_iam_instance_profile" "runner" {
  count = var.config.enabled ? 1 : 0

  role = aws_iam_role.runner[0].name
}
resource "aws_eks_access_entry" "runner" {
  count = var.config.enabled ? 1 : 0

  cluster_name      = data.aws_eks_cluster.target[0].name
  principal_arn     = aws_iam_role.runner[0].arn
  kubernetes_groups = [var.config.namespace_group]
  lifecycle {
    precondition {
      condition     = data.aws_eks_cluster.target[0].vpc_config[0].endpoint_private_access && contains(["API", "API_AND_CONFIG_MAP"], data.aws_eks_cluster.target[0].access_config[0].authentication_mode)
      error_message = "EKS private endpoint와 API 인증을 활성화하세요."
    }
  }
}
resource "aws_eks_access_policy_association" "runner" {
  count = var.config.enabled ? 1 : 0

  cluster_name  = aws_eks_access_entry.runner[0].cluster_name
  principal_arn = aws_eks_access_entry.runner[0].principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy"
  access_scope {
    type       = "namespace"
    namespaces = var.config.namespaces
  }
}
resource "aws_security_group" "runner" {
  count = var.config.enabled ? 1 : 0

  vpc_id      = data.aws_subnet.runner[0].vpc_id
  name_prefix = "${local.app.name}-"
  egress {
    protocol    = "tcp"
    from_port   = 443
    to_port     = 443
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_vpc_security_group_ingress_rule" "api" {
  count = var.config.enabled ? 1 : 0

  security_group_id            = data.aws_eks_cluster.target[0].vpc_config[0].cluster_security_group_id
  referenced_security_group_id = aws_security_group.runner[0].id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}
resource "aws_instance" "runner" {
  count = var.config.enabled ? 1 : 0

  ami                         = data.aws_ssm_parameter.ami[0].value
  instance_type               = local.runner.instance_type
  subnet_id                   = data.aws_subnet.runner[0].id
  vpc_security_group_ids      = [aws_security_group.runner[0].id]
  associate_public_ip_address = local.runner.public_ip
  iam_instance_profile        = aws_iam_instance_profile.runner[0].name
  metadata_options { http_tokens = "required" }
  root_block_device { encrypted = true }
  tags                        = merge(local.app.tags, { Name = "${local.app.name}-runner", (local.group.tag_key) = local.group.tag_value })
  user_data_replace_on_change = true
  user_data                   = templatefile("${path.module}/bootstrap.sh.tftpl", { region = var.region, helm = local.runner.helm_version })
  depends_on                  = [aws_iam_role_policy.runner[0], aws_eks_access_policy_association.runner[0], aws_vpc_security_group_ingress_rule.api[0]]
}

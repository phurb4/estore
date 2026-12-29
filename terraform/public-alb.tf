# Public phase: an ALB with HTTPS in front of the frontend.
# Everything stays off with create_public_alb = false (default). Tags come from
# the provider default_tags. The load balancer itself is created by the AWS
# Load Balancer Controller from a Kubernetes Ingress, not by Terraform.
#
# Diseno: el grupo de seguridad del ALB lo crea Terraform, no el controlador.
# Asi el acceso se decide en un solo lugar (lista vacia = nadie entra) y el
# controlador no necesita ningun permiso de escritura en EC2.

variable "create_public_alb" {
  description = "Create the public subnets, the ALB security group and what the load balancer controller needs. Billed per hour: test sessions only."
  type        = bool
  default     = false
}

variable "allowed_cidrs" {
  description = "IPv4 ranges allowed to reach the ALB over HTTPS. Empty (default): nobody can. Put them only in the local .tfvars file."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for cidr in var.allowed_cidrs :
      can(cidrnetmask(cidr)) && try(tonumber(split("/", cidr)[1]) >= 8, false)
    ])
    error_message = "Every entry of allowed_cidrs must be a valid IPv4 CIDR with a prefix of /8 or longer. Use open_to_internet to open to everybody."
  }
}

variable "open_to_internet" {
  description = "Open the ALB to 0.0.0.0/0. Default false."
  type        = bool
  default     = false
}

variable "lbc_service_account" {
  description = "Service account of the AWS Load Balancer Controller in kube-system (the Helm values use the same name)."
  type        = string
  default     = "aws-load-balancer-controller"
}

data "aws_partition" "current" {}

locals {
  alb_enabled = var.create_public_alb
  # An ALB needs subnets in at least two zones: one per zone in use.
  alb_azs = local.alb_enabled ? toset(local.azs) : toset([])
  alb_cidrs   = !local.alb_enabled ? toset([]) : var.open_to_internet ? toset(["0.0.0.0/0"]) : toset(var.allowed_cidrs)

  elb_arn_prefix = "arn:${data.aws_partition.current.partition}:elasticloadbalancing:${var.aws_region}:${data.aws_caller_identity.current.account_id}"
  ec2_sg_arns    = "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:${data.aws_caller_identity.current.account_id}:security-group/*"
}

resource "terraform_data" "alb_guard" {
  count = local.alb_enabled ? 1 : 0

  lifecycle {
    precondition {
      condition     = var.create_eks && var.create_vpc_endpoints
      error_message = "create_public_alb needs create_eks = true and create_vpc_endpoints = true."
    }
    precondition {
      condition     = var.public_domain_name != null && var.wait_for_certificate_validation
      error_message = "create_public_alb needs public_domain_name and an issued certificate (wait_for_certificate_validation = true)."
    }
  }

  depends_on = [terraform_data.account_guard]
}

# ---- Public subnets (dedicated to the load balancer) ----------------------
# Indexes 20+ so they never collide with the private ones (0..2) or the NAT
# subnet of eks_network.tf (10).
resource "aws_subnet" "alb" {
  for_each = local.alb_azs

  vpc_id                  = aws_vpc.main.id
  availability_zone       = each.key
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, 20 + index(local.azs, each.key))
  map_public_ip_on_launch = false

  tags = {
    Name                     = "${local.project}-alb-${each.key}"
    Tier                     = "public"
    "kubernetes.io/role/elb" = "1" # subnet discovery of the controller
  }

  depends_on = [terraform_data.alb_guard]
}

resource "aws_route_table" "alb" {
  count  = local.alb_enabled ? 1 : 0
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main[0].id # needs the eks_network.tf change
  }

  tags = { Name = "${local.project}-alb" }
}

resource "aws_route_table_association" "alb" {
  for_each = aws_subnet.alb

  subnet_id      = each.value.id
  route_table_id = aws_route_table.alb[0].id
}

# ---- Firewall of the ALB ---------------------------------------------------

resource "aws_security_group" "alb" {
  count       = local.alb_enabled ? 1 : 0
  name        = "${local.project}-alb"
  description = "Public load balancer: HTTPS from allowed ranges, out only to the cluster"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${local.project}-alb" }

  depends_on = [terraform_data.alb_guard]
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  for_each = local.alb_cidrs

  security_group_id = aws_security_group.alb[0].id
  description       = "HTTPS from an allowed range"
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "alb_to_cluster" {
  count = local.alb_enabled ? 1 : 0

  security_group_id            = aws_security_group.alb[0].id
  referenced_security_group_id = aws_eks_cluster.main[0].vpc_config[0].cluster_security_group_id
  description                  = "To the frontend pods (traffic and health checks)"
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
}

resource "aws_vpc_security_group_ingress_rule" "cluster_from_alb" {
  count = local.alb_enabled ? 1 : 0

  security_group_id            = aws_eks_cluster.main[0].vpc_config[0].cluster_security_group_id
  referenced_security_group_id = aws_security_group.alb[0].id
  description                  = "Frontend port from the load balancer"
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
}

# ---- Endpoint for the controller --------------------------------------------
# The nodes have no Internet: the controller calls the ELB API through this
# endpoint. No ACM endpoint: the certificate ARN is given in the Ingress, so
# there is no certificate discovery (not tested on a real cluster). The image
# repository is aws_ecr_repository.service["aws-load-balancer-controller"].
resource "aws_vpc_endpoint" "elb" {
  count = local.alb_enabled ? 1 : 0

  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.aws_region}.elasticloadbalancing"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [for subnet in aws_subnet.private : subnet.id]
  security_group_ids  = [aws_security_group.endpoints[0].id]
  private_dns_enabled = true

  tags = { Name = "${local.project}-elasticloadbalancing" }

  depends_on = [terraform_data.alb_guard]
}

# ---- IAM role of the controller (Pod Identity) -----------------------------
# Based on docs/install/iam_policy.json of v3.8.0, trimmed to "one ALB with IP
# targets and our own security group". Removed: EC2 security group writes, WAF,
# Shield, Cognito, IAM server certificates, ACM listing, NLB ARNs, Secrets
# Manager. Added: region and cluster-name conditions. NOT TESTED: if the
# controller logs AccessDenied, add only the action it names.
data "aws_iam_policy_document" "lbc_trust" {
  statement {
    sid     = "AllowEksPodIdentity"
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-namespace"
      values   = ["kube-system"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-service-account"
      values   = [var.lbc_service_account]
    }
  }
}

data "aws_iam_policy_document" "lbc" {
  # Read only. These Describe actions do not accept a resource.
  statement {
    sid = "Read"
    actions = [
      "ec2:DescribeAccountAttributes",
      "ec2:DescribeAddresses",
      "ec2:DescribeAvailabilityZones",
      "ec2:DescribeInstances",
      "ec2:DescribeInternetGateways",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DescribeRouteTables",
      "ec2:DescribeSecurityGroups",
      "ec2:DescribeSubnets",
      "ec2:DescribeTags",
      "ec2:DescribeVpcs",
      "ec2:DescribeVpcPeeringConnections",
      "ec2:DescribeCoipPools",
      "ec2:DescribeIpamPools",
      "ec2:GetCoipPoolUsage",
      "ec2:GetSecurityGroupsForVpc",
      "elasticloadbalancing:Describe*",
      "acm:DescribeCertificate",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.aws_region]
    }
  }

  statement {
    sid       = "ElbServiceLinkedRole"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["elasticloadbalancing.amazonaws.com"]
    }
  }

  # Create only load balancers and target groups tagged for this cluster.
  statement {
    sid = "CreateTagged"
    actions = [
      "elasticloadbalancing:CreateLoadBalancer",
      "elasticloadbalancing:CreateTargetGroup",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/elbv2.k8s.aws/cluster"
      values   = [local.eks_cluster_name]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.aws_region]
    }
  }

  statement {
    sid     = "TagOnCreate"
    actions = ["elasticloadbalancing:AddTags"]
    resources = [
      "${local.elb_arn_prefix}:loadbalancer/app/*/*",
      "${local.elb_arn_prefix}:targetgroup/*/*",
    ]
    condition {
      test     = "StringEquals"
      variable = "elasticloadbalancing:CreateAction"
      values   = ["CreateLoadBalancer", "CreateTargetGroup"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/elbv2.k8s.aws/cluster"
      values   = [local.eks_cluster_name]
    }
  }

  # Listeners and rules do not exist yet when tagged at creation (same as the
  # official policy: no tag condition).
  statement {
    sid = "TagListenersAndRules"
    actions = [
      "elasticloadbalancing:AddTags",
      "elasticloadbalancing:RemoveTags",
    ]
    resources = [
      "${local.elb_arn_prefix}:listener/app/*/*/*",
      "${local.elb_arn_prefix}:listener-rule/app/*/*/*",
    ]
  }

  # Everything that changes or deletes: only on resources of this cluster.
  statement {
    sid = "ManageOwn"
    actions = [
      "elasticloadbalancing:AddTags",
      "elasticloadbalancing:RemoveTags",
      "elasticloadbalancing:AddListenerCertificates",
      "elasticloadbalancing:RemoveListenerCertificates",
      "elasticloadbalancing:CreateListener",
      "elasticloadbalancing:CreateRule",
      "elasticloadbalancing:DeleteListener",
      "elasticloadbalancing:DeleteRule",
      "elasticloadbalancing:DeleteLoadBalancer",
      "elasticloadbalancing:DeleteTargetGroup",
      "elasticloadbalancing:DeregisterTargets",
      "elasticloadbalancing:ModifyListener",
      "elasticloadbalancing:ModifyListenerAttributes",
      "elasticloadbalancing:ModifyLoadBalancerAttributes",
      "elasticloadbalancing:ModifyRule",
      "elasticloadbalancing:ModifyTargetGroup",
      "elasticloadbalancing:ModifyTargetGroupAttributes",
      "elasticloadbalancing:RegisterTargets",
      "elasticloadbalancing:SetIpAddressType",
      "elasticloadbalancing:SetRulePriorities",
      "elasticloadbalancing:SetSecurityGroups",
      "elasticloadbalancing:SetSubnets",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/elbv2.k8s.aws/cluster"
      values   = [local.eks_cluster_name]
    }
  }
}

resource "aws_iam_role" "lbc" {
  count = local.alb_enabled ? 1 : 0

  name                 = "${local.project}-pod-lbc"
  description          = "EKS Pod Identity role of the AWS Load Balancer Controller."
  assume_role_policy   = data.aws_iam_policy_document.lbc_trust.json
  max_session_duration = 3600

  depends_on = [terraform_data.alb_guard]
}

resource "aws_iam_role_policy" "lbc" {
  count = local.alb_enabled ? 1 : 0

  name   = "manage-own-alb"
  role   = aws_iam_role.lbc[0].id
  policy = data.aws_iam_policy_document.lbc.json
}

resource "aws_eks_pod_identity_association" "lbc" {
  count = local.alb_enabled ? 1 : 0

  cluster_name    = aws_eks_cluster.main[0].name
  namespace       = "kube-system"
  service_account = var.lbc_service_account
  role_arn        = aws_iam_role.lbc[0].arn

  depends_on = [aws_eks_addon.pod_identity_agent]
}

# ---- Outputs used by the Kubernetes step -----------------------------------

output "lbc_repository_url" {
  description = "ECR repository for the controller image."
  value       = aws_ecr_repository.service["aws-load-balancer-controller"].repository_url
}

output "alb_security_group_id" {
  description = "Security group the Ingress must use."
  value       = one(aws_security_group.alb[*].id)
}

output "alb_subnet_cidrs" {
  description = "Ranges of the ALB subnets (ALB_CIDR in the NetworkPolicy)."
  value       = [for az in sort(keys(aws_subnet.alb)) : aws_subnet.alb[az].cidr_block]
}

output "public_certificate_arn" {
  description = "ACM certificate of the public address."
  value       = one(aws_acm_certificate.public[*].arn)
}

# The load balancer and target groups are created by the controller, not by
# Terraform, so default_tags does not reach them: pass these as defaultTags.
output "common_tags" {
  description = "Tags for the resources the controller creates."
  value       = local.common_tags
}

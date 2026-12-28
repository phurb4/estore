# Private access to AWS services. The VPC has no internet gateway and no NAT
# gateway, so workloads reach ECR, Secrets Manager and the rest only through
# the endpoints below, over the AWS network. Interface endpoints bill per hour
# and per zone, so they are created only while create_vpc_endpoints is true:
# turn it on for a test session and destroy it afterwards.

variable "create_vpc_endpoints" {
  description = "Create the VPC endpoints (they bill per hour). Keep false except during a test session."
  type        = bool
  default     = false
}

locals {
  endpoints_enabled = var.create_vpc_endpoints

  # Interface endpoints (service name suffix per the AWS PrivateLink list).
  interface_endpoints = local.endpoints_enabled ? toset([
    "ecr.api",
    "ecr.dkr",
    "secretsmanager",
    "sts",
    "logs",
    "monitoring",
  ]) : toset([])

  # Pulling an image only needs these actions (ECR documentation example).
  ecr_pull_actions = [
    "ecr:GetAuthorizationToken",
    "ecr:BatchGetImage",
    "ecr:GetDownloadUrlForLayer",
  ]
}

# Own route table for the private subnets, needed to attach the S3 gateway
# endpoint. It has no route to the internet.
resource "aws_route_table" "private" {
  count  = local.endpoints_enabled ? 1 : 0
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${local.project}-private"
  }
}

resource "aws_route_table_association" "private" {
  for_each = local.endpoints_enabled ? aws_subnet.private : {}

  subnet_id      = each.value.id
  route_table_id = aws_route_table.private[0].id
}

# Firewall of the endpoints: HTTPS only, and only from the private subnets.
# It is narrowed to the security group of the services when the cluster exists.
resource "aws_security_group" "endpoints" {
  count       = local.endpoints_enabled ? 1 : 0
  name        = "${local.project}-vpc-endpoints"
  description = "VPC endpoints of the project, HTTPS from the private subnets only"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${local.project}-vpc-endpoints"
  }
}

resource "aws_vpc_security_group_ingress_rule" "endpoints_https" {
  for_each = local.endpoints_enabled ? aws_subnet.private : {}

  security_group_id = aws_security_group.endpoints[0].id
  description       = "HTTPS from the private subnet ${each.key}"
  cidr_ipv4         = each.value.cidr_block
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

# One policy for both ECR endpoints (as the ECR documentation recommends):
# pull only. Anything else is denied through the endpoint.
data "aws_iam_policy_document" "endpoint_ecr" {
  statement {
    sid       = "PullOnly"
    effect    = "Allow"
    actions   = local.ecr_pull_actions
    resources = ["*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
}

# Secrets Manager: read only the project's own secrets.
data "aws_iam_policy_document" "endpoint_secrets" {
  statement {
    sid    = "ReadProjectSecrets"
    effect = "Allow"
    # DescribeSecret too: the Secrets Manager documentation for the CSI driver
    # (ASCP) tells to grant GetSecretValue and DescribeSecret to the pod role.
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = [for secret in aws_secretsmanager_secret.db : secret.arn]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
}

# S3 gateway: only the bucket where ECR keeps the image layers.
data "aws_iam_policy_document" "endpoint_s3" {
  statement {
    sid       = "EcrLayersOnly"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["arn:aws:s3:::prod-${var.aws_region}-starport-layer-bucket/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
}

resource "aws_vpc_endpoint" "interface" {
  for_each = local.interface_endpoints

  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.aws_region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [for subnet in aws_subnet.private : subnet.id]
  security_group_ids  = [aws_security_group.endpoints[0].id]
  private_dns_enabled = true

  # ECR and Secrets Manager get a restrictive policy. STS, Logs and Monitoring
  # keep the default policy: what a workload may do there is limited by its
  # IAM role.
  policy = (
    startswith(each.key, "ecr.") ? data.aws_iam_policy_document.endpoint_ecr.json :
    each.key == "secretsmanager" ? data.aws_iam_policy_document.endpoint_secrets.json :
    null
  )

  tags = {
    Name = "${local.project}-${replace(each.key, ".", "-")}"
  }
}

resource "aws_vpc_endpoint" "s3" {
  count = local.endpoints_enabled ? 1 : 0

  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private[0].id]
  policy            = data.aws_iam_policy_document.endpoint_s3.json

  tags = {
    Name = "${local.project}-s3"
  }
}

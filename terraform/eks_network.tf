# Network pieces for the EKS cluster. Nothing here exists unless create_eks is
# true (default false).
#
# Decision (docs/notes of the session): the nodes sit in the existing private
# subnets, which have no route to the Internet. They reach AWS only through VPC
# endpoints. endpoints.tf already provides ecr.api, ecr.dkr, secretsmanager,
# sts, logs, monitoring and the S3 gateway. The EKS private-cluster page
# (docs.aws.amazon.com/eks/latest/userguide/private-clusters.html) also lists
# ec2, eks and eks-auth (Pod Identity); cognito-idp is added so the Orders
# service can reach the user pool through its private DNS name.
# Not added: elasticloadbalancing (no load balancer in this stage), oidc-eks
# and route53 (IRSA / private zones, not used: Pod Identity is used).
#
# The Cognito "VPC interface endpoints" page says systems in a VPC can reach the
# user pool discovery endpoints (.well-known/openid-configuration and
# .well-known/jwks.json) through the cognito-idp endpoint, but not user pool
# domain endpoints, and that a user pool with a domain is incompatible with
# PrivateLink. This project's pool has no domain. Not yet tested on a real
# cluster. If the JWKS fetch still fails, set eks_internet_egress = true (NAT
# gateway below), add an Internet HTTPS rule to the pedidos NetworkPolicy and
# apply again. The same applies if an add-on image cannot be pulled through the
# ECR endpoints.

locals {
  eks_extra_interface_endpoints = var.create_eks ? toset([
    "ec2",
    "eks",
    "eks-auth",
    "cognito-idp",
  ]) : toset([])

  eks_egress_enabled = var.create_eks && var.eks_internet_egress
}

# The endpoints need the endpoint security group and the private route table
# of endpoints.tf, so the cluster cannot exist without them. This guard also
# keeps the older eks_cluster_name variable (Pod Identity associations without
# a cluster in this configuration) from creating the same associations twice.
resource "terraform_data" "eks_guard" {
  count = var.create_eks ? 1 : 0

  lifecycle {
    precondition {
      condition     = var.create_vpc_endpoints
      error_message = "create_eks needs create_vpc_endpoints = true (the nodes reach AWS only through VPC endpoints)."
    }
    precondition {
      condition     = var.eks_cluster_name == null
      error_message = "With create_eks = true leave eks_cluster_name unset: eks.tf creates the Pod Identity associations itself."
    }
  }

  depends_on = [terraform_data.account_guard]
}

resource "aws_vpc_endpoint" "eks_extra" {
  for_each = local.eks_extra_interface_endpoints

  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.aws_region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [for subnet in aws_subnet.private : subnet.id]
  security_group_ids  = [aws_security_group.endpoints[0].id]
  private_dns_enabled = true

  # Default endpoint policy: what a workload may do is limited by its IAM role
  # (the same choice endpoints.tf makes for sts and logs).
  tags = {
    Name = "${local.project}-${replace(each.key, ".", "-")}"
  }

  depends_on = [terraform_data.eks_guard]
}

# ---------------------------------------------------------------------------
# Optional fallback: outbound Internet through one NAT gateway (off by default).
# One public subnet in the first zone only (cheapest). Nothing else is placed in
# it and nothing is reachable from the Internet: the NAT gateway only opens
# outbound connections.
# ---------------------------------------------------------------------------

resource "aws_subnet" "public" {
  count = local.eks_egress_enabled ? 1 : 0

  vpc_id                  = aws_vpc.main.id
  availability_zone       = local.azs[0]
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, 10)
  map_public_ip_on_launch = false

  tags = {
    Name = "${local.project}-public-${local.azs[0]}"
    Tier = "public"
  }

  depends_on = [terraform_data.eks_guard]
}

resource "aws_internet_gateway" "main" {
  # A VPC has one Internet Gateway: shared by the NAT egress and the public ALB.
  count = local.eks_egress_enabled || var.create_public_alb ? 1 : 0

  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${local.project}-igw"
  }

  depends_on = [terraform_data.eks_guard]
}

resource "aws_route_table" "public" {
  count = local.eks_egress_enabled ? 1 : 0

  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main[0].id
  }

  tags = {
    Name = "${local.project}-public"
  }
}

resource "aws_route_table_association" "public" {
  count = local.eks_egress_enabled ? 1 : 0

  subnet_id      = aws_subnet.public[0].id
  route_table_id = aws_route_table.public[0].id
}

resource "aws_eip" "nat" {
  count = local.eks_egress_enabled ? 1 : 0

  domain = "vpc"

  tags = {
    Name = "${local.project}-nat"
  }

  depends_on = [aws_internet_gateway.main]
}

resource "aws_nat_gateway" "main" {
  count = local.eks_egress_enabled ? 1 : 0

  allocation_id = aws_eip.nat[0].id
  subnet_id     = aws_subnet.public[0].id

  tags = {
    Name = "${local.project}-nat"
  }

  depends_on = [aws_internet_gateway.main]
}

resource "aws_route" "private_default_via_nat" {
  count = local.eks_egress_enabled ? 1 : 0

  route_table_id         = aws_route_table.private[0].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.main[0].id
}

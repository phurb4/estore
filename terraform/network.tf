# Network of the project: one VPC with private subnets in separate availability
# zones (the database needs a subnet group that covers at least two). Nothing
# here is reachable from the internet: there is no internet gateway, no NAT
# gateway and no public subnet yet. Public subnets (load balancer) and the way
# private workloads reach AWS services are added in later steps.

# Zones of the region that can be used right now. The region comes from
# aws_region, so no zone name is written in the code.
data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  # The first az_count zones, in a fixed order. Raising az_count from 2 to 3
  # adds a third subnet and changes nothing that already exists.
  azs = slice(sort(data.aws_availability_zones.available.names), 0, var.az_count)
}

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${local.project}-vpc"
  }

  depends_on = [terraform_data.account_guard]
}

# Private subnets, one per zone: /24 blocks taken in order from the VPC range
# (index 0, 1, 2). Public subnets will use higher indexes later. Resources in
# these subnets never get a public address.
resource "aws_subnet" "private" {
  for_each = { for index, az in local.azs : az => index }

  vpc_id                  = aws_vpc.main.id
  availability_zone       = each.key
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, each.value)
  map_public_ip_on_launch = false

  tags = {
    Name = "${local.project}-private-${each.key}"
    Tier = "private"
  }

  depends_on = [terraform_data.account_guard]
}

# The default security group of the VPC allows nothing (no rules at all), so
# nothing can use it by accident. Each workload gets its own group later.
resource "aws_default_security_group" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${local.project}-default-deny"
  }
}

# Where the database lives: the private subnets of every zone in use.
resource "aws_db_subnet_group" "main" {
  name        = "${local.project}-db"
  description = "Private subnets of the project for the database"
  subnet_ids  = [for subnet in aws_subnet.private : subnet.id]

  tags = {
    Name = "${local.project}-db"
  }

  depends_on = [terraform_data.account_guard]
}

# Firewall of the database. No inbound rule yet: the rule "port 5432 only from
# the services" needs the security group of the services, which is created
# with the cluster. No egress rules either (Terraform removes the default
# allow-all rule when none is declared). Until a rule is added, nothing can
# reach the database.
resource "aws_security_group" "database" {
  name        = "${local.project}-database"
  description = "PostgreSQL of the project, no inbound rules yet"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${local.project}-database"
  }

  depends_on = [terraform_data.account_guard]
}

# VPC Flow Logs: a record of every connection accepted or rejected in the VPC
# (who talked to whom, on which port). It is the network evidence that the
# monitoring and response project reads later, and it answers the finding
# AWS-0178. Records go to CloudWatch Logs and are deleted after
# flow_logs_retention_days to keep the cost low.
resource "aws_cloudwatch_log_group" "flow_logs" {
  name              = "/${local.project}/vpc-flow-logs"
  retention_in_days = var.flow_logs_retention_days

  depends_on = [terraform_data.account_guard]
}

# Only the flow logs service can use this role, and only for flow logs of this
# account (protection against the confused deputy problem, as the AWS guide on
# the flow logs role recommends).
data "aws_iam_policy_document" "flow_logs_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

# The CloudWatch Logs actions of the AWS guide, limited to this log group (the
# guide uses "*"). CreateLogGroup is left out on purpose: Terraform creates the
# group, so the role never needs to.
data "aws_iam_policy_document" "flow_logs_write" {
  statement {
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
    ]
    resources = ["${aws_cloudwatch_log_group.flow_logs.arn}:*"]
  }

  statement {
    actions   = ["logs:DescribeLogGroups"]
    resources = ["*"]
  }
}

resource "aws_iam_role" "flow_logs" {
  name               = "${local.project}-vpc-flow-logs"
  description        = "Lets VPC Flow Logs write to its CloudWatch log group"
  assume_role_policy = data.aws_iam_policy_document.flow_logs_trust.json

  depends_on = [terraform_data.account_guard]
}

resource "aws_iam_role_policy" "flow_logs" {
  name   = "write-flow-logs"
  role   = aws_iam_role.flow_logs.id
  policy = data.aws_iam_policy_document.flow_logs_write.json
}

resource "aws_flow_log" "main" {
  vpc_id          = aws_vpc.main.id
  traffic_type    = "ALL"
  log_destination = aws_cloudwatch_log_group.flow_logs.arn
  iam_role_arn    = aws_iam_role.flow_logs.arn

  tags = {
    Name = "${local.project}-vpc-flow-logs"
  }

  depends_on = [aws_iam_role_policy.flow_logs]
}

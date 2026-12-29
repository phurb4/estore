# Temporary identity of the db-init Job (initial database load). It only reads
# the three database secrets. Everything here is off by default: turn it on with
# create_db_init_identity = true in the local (git-ignored) values file only
# while seeding the database, then set it back to false and apply again so the
# role and its Pod Identity association are removed.

variable "create_db_init_identity" {
  description = "Create the temporary IAM role that lets the db-init Job read the database secrets. true only while seeding the database, then false again. Needs create_eks = true."
  type        = bool
  default     = false
}

locals {
  db_init_enabled = var.create_eks && var.create_db_init_identity
}

data "aws_iam_policy_document" "db_init_trust" {
  count = local.db_init_enabled ? 1 : 0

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
      values   = [var.k8s_namespace]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-service-account"
      values   = ["db-init"]
    }
  }
}

resource "aws_iam_role" "db_init" {
  count = local.db_init_enabled ? 1 : 0

  name                 = "${local.project}-pod-db-init"
  description          = "Temporary role of the db-init Job: reads the database secrets."
  assume_role_policy   = data.aws_iam_policy_document.db_init_trust[0].json
  max_session_duration = 3600

  depends_on = [terraform_data.eks_guard]
}

data "aws_iam_policy_document" "db_init_secrets" {
  count = local.db_init_enabled ? 1 : 0

  statement {
    sid       = "ReadDatabaseSecretsForInitialLoad"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = [for key in ["master", "api", "orders"] : aws_secretsmanager_secret.db[key].arn]
  }
}

resource "aws_iam_role_policy" "db_init_secrets" {
  count = local.db_init_enabled ? 1 : 0

  name   = "read-db-secrets"
  role   = aws_iam_role.db_init[0].id
  policy = data.aws_iam_policy_document.db_init_secrets[0].json
}

resource "aws_eks_pod_identity_association" "db_init" {
  count = local.db_init_enabled ? 1 : 0

  cluster_name    = aws_eks_cluster.main[0].name
  namespace       = var.k8s_namespace
  service_account = "db-init"
  role_arn        = aws_iam_role.db_init[0].arn

  depends_on = [aws_eks_addon.pod_identity_agent]
}

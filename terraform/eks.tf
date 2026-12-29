# Amazon EKS for the test session on real AWS. EVERYTHING in this file is behind
# create_eks (default false): with the default the plan is unchanged, on Floci
# and on real AWS. Floci is not used to test it. See eks_variables.tf and
# eks_network.tf (VPC endpoints, optional NAT fallback).
#
# Design:
#  - Nodes only in the private subnets, no public IP, no Internet route.
#  - Kubernetes API: private endpoint on, public endpoint limited to
#    eks_public_access_cidrs (kubectl from the operator's machine).
#  - Access to the API through access entries (API mode); the identity that
#    creates the cluster becomes its administrator (bootstrap permissions).
#  - Pod Identity (not IRSA): one role per service, defined in pod_identity.tf,
#    each reading only its own secret. The node role has no Secrets Manager access.
#  - No load balancer in this stage: the store is reached with kubectl port-forward.
# Tags come from the provider default_tags (see providers.tf).

locals {
  eks_cluster_name = "${local.project}-eks"

  # Control plane log types ("control-plane-logs" page of the EKS user guide).
  eks_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
}

# ---------------------------------------------------------------------------
# Roles
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "eks_cluster_trust" {
  statement {
    sid     = "EksControlPlane"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "eks_cluster" {
  count = var.create_eks ? 1 : 0

  name               = "${local.project}-eks-cluster"
  description        = "Role of the EKS control plane."
  assume_role_policy = data.aws_iam_policy_document.eks_cluster_trust.json

  depends_on = [terraform_data.eks_guard]
}

resource "aws_iam_role_policy_attachment" "eks_cluster" {
  count = var.create_eks ? 1 : 0

  role       = aws_iam_role.eks_cluster[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

data "aws_iam_policy_document" "eks_node_trust" {
  statement {
    sid     = "Ec2Nodes"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "eks_node" {
  count = var.create_eks ? 1 : 0

  name               = "${local.project}-eks-node"
  description        = "Role of the EKS worker nodes: join the cluster, networking and pull images from ECR. No Secrets Manager access."
  assume_role_policy = data.aws_iam_policy_document.eks_node_trust.json

  depends_on = [terraform_data.eks_guard]
}

# Managed policies named in the "create-node-role" page of the EKS user guide.
# AmazonEKS_CNI_Policy is on the node role for simplicity; the page prefers a
# separate role for the aws-node service account (a later improvement).
resource "aws_iam_role_policy_attachment" "eks_node" {
  for_each = var.create_eks ? toset([
    "AmazonEKSWorkerNodePolicy",
    "AmazonEKS_CNI_Policy",
    "AmazonEC2ContainerRegistryPullOnly",
  ]) : toset([])

  role       = aws_iam_role.eks_node[0].name
  policy_arn = "arn:aws:iam::aws:policy/${each.key}"
}

# ---------------------------------------------------------------------------
# Cluster
# ---------------------------------------------------------------------------

# Created here (and not by EKS) so that destroy removes it and the retention is
# short. UNVERIFIED in the documentation: that EKS accepts a log group that
# already exists with this name.
resource "aws_cloudwatch_log_group" "eks" {
  count = var.create_eks ? 1 : 0

  name              = "/aws/eks/${local.eks_cluster_name}/cluster"
  retention_in_days = var.eks_log_retention_days

  tags = {
    Name = "${local.eks_cluster_name}-control-plane-logs"
  }

  depends_on = [terraform_data.eks_guard]
}

# Customer managed key for the envelope encryption of the Kubernetes secrets.
# Cost (AWS KMS pricing page): 1 USD per month per key, prorated hourly; the
# first and second rotation add 1 USD per month each; requests beyond the free
# tier are billed. A key pending deletion is not billed.
# Destroy: Terraform schedules the key for deletion (7 days, the shortest
# waiting period KMS allows; the key can be restored only within that window).
# The cluster depends on the key, so the cluster is destroyed first. Never
# delete the key while a cluster that uses it exists: EKS documents that it
# leaves the cluster degraded. Once encryption is enabled it cannot be disabled.
# No key policy is set: the default policy (account root, IAM decides) applies.
# The identity that creates the cluster needs kms:DescribeKey and
# kms:CreateGrant (EKS "enable-kms" page).
resource "aws_kms_key" "eks_secrets" {
  count = var.create_eks ? 1 : 0

  description             = "Envelope encryption of the Kubernetes secrets of the ${local.eks_cluster_name} cluster."
  deletion_window_in_days = 7
  enable_key_rotation     = true

  tags = {
    Name = "${local.eks_cluster_name}-secrets"
  }

  depends_on = [terraform_data.eks_guard]
}

resource "aws_eks_cluster" "main" {
  count = var.create_eks ? 1 : 0

  name     = local.eks_cluster_name
  role_arn = aws_iam_role.eks_cluster[0].arn
  version  = var.eks_kubernetes_version

  enabled_cluster_log_types = local.eks_log_types

  encryption_config {
    resources = ["secrets"]
    provider {
      key_arn = aws_kms_key.eks_secrets[0].arn
    }
  }

  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = true
  }

  # Never move to extended support (six times the hourly price) by surprise.
  upgrade_policy {
    support_type = "STANDARD"
  }

  vpc_config {
    subnet_ids              = [for subnet in aws_subnet.private : subnet.id]
    endpoint_private_access = true
    endpoint_public_access  = true
    public_access_cidrs     = var.eks_public_access_cidrs
  }

  tags = {
    Name = local.eks_cluster_name
  }

  depends_on = [
    terraform_data.eks_guard,
    aws_iam_role_policy_attachment.eks_cluster,
    aws_cloudwatch_log_group.eks,
  ]
}

# The database accepts PostgreSQL traffic only from the cluster security group
# (the one EKS attaches to the nodes, which the pods use too). Pod-level
# restriction is done with the NetworkPolicies of k8s/networkpolicies.yaml.
resource "aws_vpc_security_group_ingress_rule" "database_from_cluster" {
  count = var.create_eks ? 1 : 0

  security_group_id            = aws_security_group.database.id
  referenced_security_group_id = aws_eks_cluster.main[0].vpc_config[0].cluster_security_group_id
  description                  = "PostgreSQL from the EKS cluster security group"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

# ---------------------------------------------------------------------------
# Nodes
# ---------------------------------------------------------------------------

# Launch template used only to enforce IMDSv2 on the nodes: tokens required and
# a hop limit of 1, so a pod (not host-network) cannot reach the instance
# metadata and the node role credentials. It sets no instance type, AMI, subnet
# or instance profile: the EKS "launch-templates" page says the node group sets
# those. UNVERIFIED: that every add-on works with hop limit 1. The same page
# says containers that use IMDSv2 need a hop limit of 2; none of this project's
# pods should (Pod Identity, no service account token), but check after creation.
resource "aws_launch_template" "eks_node" {
  count = var.create_eks ? 1 : 0

  name_prefix            = "${local.project}-eks-node-"
  description            = "EKS worker nodes: IMDSv2 required, hop limit 1."
  update_default_version = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  # Tags of the instances and volumes the node group launches.
  tag_specifications {
    resource_type = "instance"
    tags          = merge(local.common_tags, { Name = "${local.project}-eks-node" })
  }

  tag_specifications {
    resource_type = "volume"
    tags          = merge(local.common_tags, { Name = "${local.project}-eks-node" })
  }

  tags = {
    Name = "${local.project}-eks-node"
  }

  depends_on = [terraform_data.eks_guard]
}

resource "aws_eks_node_group" "main" {
  count = var.create_eks ? 1 : 0

  cluster_name    = aws_eks_cluster.main[0].name
  node_group_name = "${local.project}-main"
  node_role_arn   = aws_iam_role.eks_node[0].arn
  subnet_ids      = [for subnet in aws_subnet.private : subnet.id]

  ami_type       = "AL2023_x86_64_STANDARD"
  capacity_type  = "ON_DEMAND"
  instance_types = [var.eks_node_instance_type]

  launch_template {
    id      = aws_launch_template.eks_node[0].id
    version = aws_launch_template.eks_node[0].latest_version
  }

  scaling_config {
    desired_size = var.eks_node_count
    min_size     = var.eks_node_count
    max_size     = var.eks_node_count
  }

  update_config {
    max_unavailable = 1
  }

  tags = {
    Name = "${local.project}-main"
  }

  # The nodes must reach ECR, EC2 and the EKS APIs before they can join.
  depends_on = [
    aws_iam_role_policy_attachment.eks_node,
    aws_vpc_endpoint.interface,
    aws_vpc_endpoint.eks_extra,
    aws_vpc_endpoint.s3,
    aws_route_table_association.private,
    aws_route.private_default_via_nat,
  ]
}

# ---------------------------------------------------------------------------
# Add-ons. Versions are not pinned: EKS installs the default version for the
# cluster version (pin them with addon_version for a repeatable session).
# resolve_conflicts_on_create = OVERWRITE lets the managed add-on replace the
# self-managed copy that EKS installs at cluster creation.
# ---------------------------------------------------------------------------

resource "aws_eks_addon" "vpc_cni" {
  count = var.create_eks ? 1 : 0

  cluster_name = aws_eks_cluster.main[0].name
  addon_name   = "vpc-cni"

  # Makes the NetworkPolicies of k8s/networkpolicies.yaml effective ("cni-network-
  # policy-configure" page: enableNetworkPolicy = "true").
  configuration_values = jsonencode({
    enableNetworkPolicy = "true"
  })

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"
}

resource "aws_eks_addon" "kube_proxy" {
  count = var.create_eks ? 1 : 0

  cluster_name                = aws_eks_cluster.main[0].name
  addon_name                  = "kube-proxy"
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"
}

resource "aws_eks_addon" "coredns" {
  count = var.create_eks ? 1 : 0

  cluster_name                = aws_eks_cluster.main[0].name
  addon_name                  = "coredns"
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  # CoreDNS pods need nodes to run.
  depends_on = [aws_eks_node_group.main]
}

resource "aws_eks_addon" "pod_identity_agent" {
  count = var.create_eks ? 1 : 0

  cluster_name = aws_eks_cluster.main[0].name
  addon_name   = "eks-pod-identity-agent"

  depends_on = [aws_eks_node_group.main]
}

# Secrets Store CSI Driver provider for AWS (ASCP): mounts the Secrets Manager
# secrets as files (k8s/secretproviderclass.yaml). UNVERIFIED: the AWS pages do
# not say whether this add-on also installs the upstream CSI driver, nor from
# which registry its images come. Check after creation:
#   kubectl get csidriver secrets-store.csi.k8s.io
resource "aws_eks_addon" "secrets_store_csi_driver_provider" {
  count = var.create_eks ? 1 : 0

  cluster_name = aws_eks_cluster.main[0].name
  addon_name   = "aws-secrets-store-csi-driver-provider"

  depends_on = [aws_eks_node_group.main, aws_eks_addon.pod_identity_agent]
}

# ---------------------------------------------------------------------------
# Pod Identity: ServiceAccounts productos and pedidos of the namespace estore
# (k8s/productos.yaml, k8s/pedidos.yaml). The roles and their least-privilege
# policies are in pod_identity.tf.
# ---------------------------------------------------------------------------

resource "aws_eks_pod_identity_association" "eks_service" {
  for_each = var.create_eks ? local.pod_identity_services : {}

  cluster_name    = aws_eks_cluster.main[0].name
  namespace       = var.k8s_namespace
  service_account = each.value.service_account
  role_arn        = aws_iam_role.pod_identity[each.key].arn

  tags = { Service = each.key }

  depends_on = [aws_eks_addon.pod_identity_agent]
}

# Name of the cluster, read by the public-phase scripts (null when create_eks is false).
output "eks_cluster_name" {
  description = "Name of the EKS cluster (null when create_eks is false)."
  value       = one(aws_eks_cluster.main[*].name)
}

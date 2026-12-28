# Variables of the optional EKS cluster (eks.tf, eks_network.tf). Everything is
# behind create_eks, which is false by default: with the default values the
# plan is the same as before these files existed (Floci and real AWS).

variable "create_eks" {
  description = "Create the EKS cluster, its node group, add-ons and the extra VPC endpoints it needs. They bill per hour: true only during a test session, and destroy afterwards. Needs create_vpc_endpoints = true."
  type        = bool
  default     = false
}

variable "eks_kubernetes_version" {
  description = "Kubernetes version of the cluster. Must be a version in STANDARD support (extended support costs six times more per hour). Check the EKS 'Kubernetes versions' page before each session."
  type        = string
  default     = "1.37"

  validation {
    condition     = can(regex("^1\\.[0-9]{2}$", var.eks_kubernetes_version))
    error_message = "eks_kubernetes_version must look like 1.37."
  }
}

# No usable default on purpose: an empty list is refused when create_eks is
# true, and EKS opens the public endpoint to the whole Internet when no CIDR
# is given. Put your own address range in the (git-ignored) values file.
variable "eks_public_access_cidrs" {
  description = "CIDR blocks allowed to reach the PUBLIC endpoint of the Kubernetes API (kubectl). Required when create_eks is true. 0.0.0.0/0 and any /0 are refused."
  type        = list(string)
  default     = []

  validation {
    condition     = !var.create_eks || length(var.eks_public_access_cidrs) > 0
    error_message = "create_eks is true: set eks_public_access_cidrs (for example your own address as a /32). An empty list would leave the API endpoint open to the Internet."
  }

  validation {
    condition = alltrue([
      for cidr in var.eks_public_access_cidrs :
      can(cidrnetmask(cidr)) && tonumber(split("/", cidr)[1]) >= 8
    ])
    error_message = "Every entry of eks_public_access_cidrs must be a valid CIDR block with a prefix of /8 or longer (never 0.0.0.0/0)."
  }
}

variable "eks_node_instance_type" {
  description = "EC2 instance type of the worker nodes (x86_64: the project images are built for amd64). m7i-flex.large is eligible on AWS free-plan accounts; t3.medium is not (verified in us-east-2 on 2026-12-27)."
  type        = string
  default     = "m7i-flex.large"
}

variable "eks_node_count" {
  description = "Number of worker nodes (fixed size: minimum = maximum = desired)."
  type        = number
  default     = 2

  validation {
    condition     = var.eks_node_count >= 1 && var.eks_node_count <= 3
    error_message = "eks_node_count must be between 1 and 3."
  }
}

variable "eks_log_retention_days" {
  description = "Days the control plane logs are kept in CloudWatch Logs (a value CloudWatch accepts, for example 1, 3, 5, 7, 14)."
  type        = number
  default     = 7
}

# Fallback if a workload cannot work with VPC endpoints only (see the notes in
# eks_network.tf). It adds the first public subnet, an Internet gateway and a
# NAT gateway (billed per hour and per GB). Leave false unless the test shows
# it is needed.
variable "eks_internet_egress" {
  description = "Give the private subnets outbound Internet access through one NAT gateway. Only with create_eks = true. Default false: private subnets stay without Internet."
  type        = bool
  default     = false
}

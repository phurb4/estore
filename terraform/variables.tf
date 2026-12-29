variable "environment" {
  description = "Environment name, used in tags (for example floci or aws)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9-]{1,20}$", var.environment))
    error_message = "environment must be 1-20 characters: lowercase letters, digits and hyphens."
  }
}

variable "aws_region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "aws_endpoint_url" {
  description = "Emulator address (Floci). Leave null for real AWS."
  type        = string
  default     = null
}

variable "expected_account_id" {
  description = "12-digit account this environment must run against. Terraform stops if the account in use is different (protection against hitting the wrong account)."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.expected_account_id))
    error_message = "expected_account_id must be exactly 12 digits."
  }
}

variable "db_engine_version" {
  description = "PostgreSQL version for RDS. Pinned to a minor release so security fixes are explicit; check the list with aws rds describe-db-engine-versions before each session."
  type        = string
  default     = "18.7"
}

variable "db_instance_class" {
  description = "RDS instance size."
  type        = string
  default     = "db.t4g.micro"
}

variable "state_bucket_name" {
  description = "Name of the S3 bucket that holds the Terraform state (the same value as bucket in the .tfbackend file; a backend block cannot read variables, so it is repeated here for the IAM policy)."
  type        = string
}

variable "state_key" {
  description = "Object key of the state file (must match key in backend.tf)."
  type        = string
  default     = "estore/terraform.tfstate"
}

variable "protect_database" {
  description = "true on real AWS: deletion protection on and a final snapshot on destroy. false only for the emulator."
  type        = bool
  default     = true
}

variable "secret_recovery_days" {
  description = "Days a deleted secret stays recoverable: 0 (delete at once, emulator only) or 7 to 30."
  type        = number
  default     = 7

  validation {
    condition     = var.secret_recovery_days == 0 || (var.secret_recovery_days >= 7 && var.secret_recovery_days <= 30)
    error_message = "secret_recovery_days must be 0 or between 7 and 30."
  }
}

variable "budget_limit_usd" {
  description = "Monthly cost limit in USD for the budget alarm."
  type        = number
  default     = 10

  validation {
    condition     = var.budget_limit_usd > 0
    error_message = "budget_limit_usd must be greater than 0."
  }
}

variable "budget_alert_emails" {
  description = "Addresses that receive the budget alarms. Set them in the values file of each environment."
  type        = list(string)

  validation {
    condition     = length(var.budget_alert_emails) > 0
    error_message = "Give at least one address in budget_alert_emails."
  }
}

variable "force_delete_repositories" {
  description = "Allow destroying image repositories that still contain images. Only for the emulator."
  type        = bool
  default     = false
}

variable "eks_cluster_name" {
  description = "Name of the EKS cluster for the Pod Identity associations. Leave null for the emulator (only the roles are created); set it on real AWS."
  type        = string
  default     = null
}

variable "k8s_namespace" {
  description = "Kubernetes namespace of the services (see k8s/namespace.yaml)."
  type        = string
  default     = "estore"
}

variable "vpc_cidr" {
  description = "Address range of the project VPC (private range). Pick one that does not overlap networks you may connect later. Subnets are /24 blocks of it."
  type        = string
  default     = "10.20.0.0/16"

  validation {
    condition     = can(cidrnetmask(var.vpc_cidr)) && tonumber(split("/", var.vpc_cidr)[1]) >= 16 && tonumber(split("/", var.vpc_cidr)[1]) <= 20
    error_message = "vpc_cidr must be a valid range with a prefix between /16 and /20 (so /24 subnets fit)."
  }
}

variable "az_count" {
  description = "Availability zones used for the private subnets: 2 (minimum for the database) or 3."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count must be 2 or 3."
  }
}

variable "db_multi_az" {
  description = "Keep a standby copy of the database in another zone. Roughly doubles the database cost, so it stays off until it is decided."
  type        = bool
  default     = false
}

variable "flow_logs_retention_days" {
  description = "Days the VPC flow log records are kept in CloudWatch Logs. Must be a value CloudWatch accepts (for example 7, 14, 30, 90)."
  type        = number
  default     = 14
}

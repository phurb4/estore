# Public TLS certificate for the store's address (used later by the load balancer).
# ACM public certificates used with Elastic Load Balancing are free. The domain is
# validated by DNS: the DNS provider (outside AWS) needs one CNAME record, shown by
# the acm_validation_records output. Keep that record in place so ACM can renew the
# certificate by itself. Nothing is created while public_domain_name is null.
# Tags come from the provider default_tags (see providers.tf).

variable "public_domain_name" {
  description = "Fully qualified domain name of the public store address, for example store.example.test. Null (default) creates no certificate. Put the real value only in your local .tfvars file."
  type        = string
  default     = null

  validation {
    condition     = var.public_domain_name == null || can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,}$", var.public_domain_name))
    error_message = "public_domain_name must be a lowercase fully qualified domain name, for example store.example.test."
  }
}

variable "wait_for_certificate_validation" {
  description = "When true, Terraform waits until ACM reports the certificate as issued, which only happens after the DNS record exists. Leave false for the first apply, set true once the CNAME is in place."
  type        = bool
  default     = false
}

resource "aws_acm_certificate" "public" {
  count = var.public_domain_name == null ? 0 : 1

  domain_name       = var.public_domain_name
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [terraform_data.account_guard]
}

resource "aws_acm_certificate_validation" "public" {
  count = var.public_domain_name != null && var.wait_for_certificate_validation ? 1 : 0

  certificate_arn = aws_acm_certificate.public[0].arn
}

# The CNAME record(s) to create at the DNS provider. Name and value are public
# DNS data (no account information).
output "acm_validation_records" {
  description = "DNS records that prove control of the domain to ACM."
  value = var.public_domain_name == null ? [] : [
    for option in aws_acm_certificate.public[0].domain_validation_options : {
      name  = option.resource_record_name
      type  = option.resource_record_type
      value = option.resource_record_value
    }
  ]
}

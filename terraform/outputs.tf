output "account_id" {
  description = "Account Terraform is working against (check it is the expected one)."
  value       = data.aws_caller_identity.current.account_id
}

output "repository_urls" {
  description = "Image repository address of each service."
  value       = { for name, repo in aws_ecr_repository.service : name => repo.repository_url }
}

output "pod_identity_role_arns" {
  description = "IAM role of each service for EKS Pod Identity."
  value       = { for name, role in aws_iam_role.pod_identity : name => role.arn }
}

output "vpc_id" {
  description = "VPC of the project."
  value       = aws_vpc.main.id
}

output "private_subnet_ids" {
  description = "Private subnet of each availability zone."
  value       = { for az, subnet in aws_subnet.private : az => subnet.id }
}

output "vpc_cidr" {
  description = "CIDR block of the VPC (the VPC endpoints are inside it). Used to fill VPC_CIDR in k8s/networkpolicies.yaml."
  value       = aws_vpc.main.cidr_block
}

output "database_subnet_cidrs" {
  description = "CIDR block of each private subnet of the database subnet group (RDS), in availability zone order. Used to fill DB_CIDR in k8s/networkpolicies.yaml."
  value       = [for az in sort(keys(aws_subnet.private)) : aws_subnet.private[az].cidr_block]
}

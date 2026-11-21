output "vpc_id" {
  description = "VPC ID."
  value       = module.network.vpc_id
}

output "private_subnet_ids" {
  description = "Private subnets for EKS node groups."
  value       = module.network.private_subnet_ids
}

output "nat_public_ips" {
  description = "Egress IPs to allow-list on-prem."
  value       = module.network.nat_public_ips
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "eu-central-1"
}

variable "environment" {
  description = "dev | stage | prod"
  type        = string
  default     = "dev"
}

variable "cidr_block" {
  description = "VPC CIDR; must not overlap on-prem (10.0.0.0/12) or other VPCs."
  type        = string
  default     = "10.40.0.0/16"
}

variable "azs" {
  description = "Availability zones."
  type        = list(string)
  default     = ["eu-central-1a", "eu-central-1b", "eu-central-1c"]
}

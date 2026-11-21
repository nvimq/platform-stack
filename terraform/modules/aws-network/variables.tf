variable "name" {
  description = "Name prefix for every resource (e.g. platform-prod)."
  type        = string
}

variable "cidr_block" {
  description = "VPC CIDR. Must not overlap on-prem ranges if a VPN/Direct Connect is planned."
  type        = string
  default     = "10.40.0.0/16"

  validation {
    condition     = can(cidrhost(var.cidr_block, 0)) && tonumber(split("/", var.cidr_block)[1]) <= 20
    error_message = "cidr_block must be a valid CIDR of /20 or larger."
  }
}

variable "azs" {
  description = "Availability zones to spread subnets across (2-3)."
  type        = list(string)

  validation {
    condition     = length(var.azs) >= 2 && length(var.azs) <= 3
    error_message = "Use 2 or 3 availability zones."
  }
}

variable "nat_mode" {
  description = "none = no NAT (private subnets isolated), single = one shared NAT (cheap, single-AZ failure domain), per_az = one NAT per AZ (HA)."
  type        = string
  default     = "single"

  validation {
    condition     = contains(["none", "single", "per_az"], var.nat_mode)
    error_message = "nat_mode must be none, single or per_az."
  }
}

variable "enable_flow_logs" {
  description = "Ship VPC flow logs to CloudWatch Logs."
  type        = bool
  default     = true
}

variable "flow_logs_retention_days" {
  description = "CloudWatch retention for flow logs."
  type        = number
  default     = 30
}

variable "eks_cluster_name" {
  description = "If set, subnets get kubernetes.io tags so the AWS Load Balancer Controller can discover them."
  type        = string
  default     = null
}

variable "tags" {
  description = "Tags merged into every resource."
  type        = map(string)
  default     = {}
}

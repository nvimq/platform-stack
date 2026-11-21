variable "name" {
  description = "Namespace name. Usually <team>-<env>, e.g. payments-prod."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$", var.name))
    error_message = "name must be a valid DNS-1123 label (lowercase alphanumerics and '-', max 63 chars)."
  }
}

variable "team" {
  description = "Owning team; used for labels and cost allocation."
  type        = string
}

variable "environment" {
  description = "Environment label."
  type        = string

  validation {
    condition     = contains(["dev", "stage", "prod"], var.environment)
    error_message = "environment must be one of dev, stage, prod."
  }
}

variable "labels" {
  description = "Extra labels for the namespace."
  type        = map(string)
  default     = {}
}

variable "quota" {
  description = "ResourceQuota hard limits for the whole namespace."
  type = object({
    requests_cpu    = string
    requests_memory = string
    limits_cpu      = string
    limits_memory   = string
    pods            = number
    services_lb     = optional(number, 0)
    pvcs            = optional(number, 10)
    storage         = optional(string, "100Gi")
  })
  default = {
    requests_cpu    = "4"
    requests_memory = "8Gi"
    limits_cpu      = "8"
    limits_memory   = "16Gi"
    pods            = 50
  }
}

variable "container_defaults" {
  description = "LimitRange defaults applied to containers that do not set requests/limits."
  type = object({
    request_cpu    = string
    request_memory = string
    limit_cpu      = string
    limit_memory   = string
    max_cpu        = optional(string, "4")
    max_memory     = optional(string, "8Gi")
  })
  default = {
    request_cpu    = "100m"
    request_memory = "128Mi"
    limit_cpu      = "500m"
    limit_memory   = "512Mi"
  }
}

variable "admin_groups" {
  description = "IdP groups bound to the built-in 'admin' ClusterRole inside the namespace."
  type        = list(string)
  default     = []
}

variable "developer_groups" {
  description = "IdP groups bound to the built-in 'edit' ClusterRole."
  type        = list(string)
  default     = []
}

variable "viewer_groups" {
  description = "IdP groups bound to the built-in 'view' ClusterRole."
  type        = list(string)
  default     = []
}

variable "create_ci_service_account" {
  description = "Create a 'ci-deployer' ServiceAccount with 'edit' rights for pipelines (GitLab agent / OIDC preferred in prod)."
  type        = bool
  default     = true
}

variable "allowed_ingress_namespaces" {
  description = "Namespaces whose pods may reach this namespace (ingress controller, monitoring)."
  type        = list(string)
  default     = ["ingress-nginx", "monitoring"]
}

variable "restrict_egress" {
  description = "When true, egress is limited to DNS, the namespace itself and egress_cidrs."
  type        = bool
  default     = false
}

variable "egress_cidrs" {
  description = "CIDRs allowed for egress when restrict_egress = true (databases, RabbitMQ, external APIs)."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for c in var.egress_cidrs : can(cidrhost(c, 0))])
    error_message = "egress_cidrs must contain valid CIDR blocks."
  }
}

variable "kubeconfig_path" {
  description = "Path to kubeconfig."
  type        = string
  default     = "~/.kube/config"
}

variable "kube_context" {
  description = "kubeconfig context to target."
  type        = string
  default     = "kind-platform-stack"
}

variable "environment" {
  description = "dev | stage | prod"
  type        = string
  default     = "dev"
}

variable "teams" {
  description = "Teams and their namespace settings."
  type = map(object({
    developer_groups = list(string)
    restrict_egress  = optional(bool, false)
    egress_cidrs     = optional(list(string), [])
    quota = optional(object({
      requests_cpu    = string
      requests_memory = string
      limits_cpu      = string
      limits_memory   = string
      pods            = number
      services_lb     = optional(number, 0)
      pvcs            = optional(number, 10)
      storage         = optional(string, "100Gi")
      }), {
      requests_cpu    = "2"
      requests_memory = "4Gi"
      limits_cpu      = "4"
      limits_memory   = "8Gi"
      pods            = 30
    })
  }))
  default = {
    payments = {
      developer_groups = ["payments-devs"]
      restrict_egress  = true
      egress_cidrs     = ["10.20.0.0/24"] # PostgreSQL + RabbitMQ subnet
    }
    matching = {
      developer_groups = ["matching-devs"]
    }
  }
}

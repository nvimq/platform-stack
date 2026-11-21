# Root module: team namespaces on a Kubernetes cluster.
# Runnable against the local kind cluster (`make tf-kind-apply`), which makes the
# module demonstrable end to end; in prod the same code targets EKS/AKS/on-prem.

terraform {
  required_version = ">= 1.10" # use_lockfile for S3 needs >= 1.10

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.0"
    }
  }

  # Remote state. Local state is used for the kind demo; for a shared
  # environment uncomment and run `terraform init -migrate-state`.
  # S3-native locking (use_lockfile) replaced the DynamoDB lock table in 1.10+.
  #
  # backend "s3" {
  #   bucket       = "nvimq-platform-tfstate"
  #   key          = "live/k8s-teams/terraform.tfstate"
  #   region       = "eu-central-1"
  #   encrypt      = true
  #   use_lockfile = true
  # }
}

provider "kubernetes" {
  config_path    = var.kubeconfig_path
  config_context = var.kube_context
}

module "team" {
  source   = "../../modules/k8s-team-namespace"
  for_each = var.teams

  name                       = "${each.key}-${var.environment}"
  team                       = each.key
  environment                = var.environment
  quota                      = each.value.quota
  developer_groups           = each.value.developer_groups
  viewer_groups              = ["sre"]
  admin_groups               = ["platform-admins"]
  restrict_egress            = each.value.restrict_egress
  egress_cidrs               = each.value.egress_cidrs
  allowed_ingress_namespaces = ["ingress-nginx", "monitoring"]
}

# Refactoring example: the payments namespace used to be a standalone
# `module "payments"` block. `moved` tells Terraform it is the same object
# now living at module.team["payments"], so state is re-addressed instead of
# the namespace being destroyed and recreated (which would delete workloads).
moved {
  from = module.payments
  to   = module.team["payments"]
}

# Adoption example: bring a namespace someone created by hand under
# Terraform management without recreating it. Uncomment, run `terraform plan`
# (shows "will be imported"), apply, then delete the block.
#
# import {
#   to = module.team["legacy-billing"].kubernetes_namespace_v1.this
#   id = "legacy-billing-dev"
# }

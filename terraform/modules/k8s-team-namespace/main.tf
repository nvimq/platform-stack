locals {
  labels = merge(var.labels, {
    "app.kubernetes.io/managed-by"       = "terraform"
    "platform.nvimq.dev/team"            = var.team
    "platform.nvimq.dev/environment"     = var.environment
    "pod-security.kubernetes.io/enforce" = var.environment == "prod" ? "restricted" : "baseline"
    "pod-security.kubernetes.io/warn"    = "restricted"
  })

  role_bindings = merge(
    { for g in var.admin_groups : "admin-${g}" => { role = "admin", group = g } },
    { for g in var.developer_groups : "edit-${g}" => { role = "edit", group = g } },
    { for g in var.viewer_groups : "view-${g}" => { role = "view", group = g } },
  )
}

resource "kubernetes_namespace_v1" "this" {
  metadata {
    name   = var.name
    labels = local.labels
  }
}

resource "kubernetes_resource_quota_v1" "this" {
  metadata {
    name      = "team-quota"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }
  spec {
    hard = {
      "requests.cpu"           = var.quota.requests_cpu
      "requests.memory"        = var.quota.requests_memory
      "limits.cpu"             = var.quota.limits_cpu
      "limits.memory"          = var.quota.limits_memory
      "pods"                   = tostring(var.quota.pods)
      "services.loadbalancers" = tostring(var.quota.services_lb)
      "persistentvolumeclaims" = tostring(var.quota.pvcs)
      "requests.storage"       = var.quota.storage
    }
  }
}

# Without a LimitRange, a ResourceQuota on cpu/memory rejects every pod that
# does not declare requests/limits. Defaults keep such pods schedulable.
resource "kubernetes_limit_range_v1" "this" {
  metadata {
    name      = "container-defaults"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }
  spec {
    limit {
      type = "Container"
      default_request = {
        cpu    = var.container_defaults.request_cpu
        memory = var.container_defaults.request_memory
      }
      default = {
        cpu    = var.container_defaults.limit_cpu
        memory = var.container_defaults.limit_memory
      }
      max = {
        cpu    = var.container_defaults.max_cpu
        memory = var.container_defaults.max_memory
      }
    }
  }
}

resource "kubernetes_role_binding_v1" "groups" {
  for_each = local.role_bindings

  metadata {
    name      = each.key
    namespace = kubernetes_namespace_v1.this.metadata[0].name
    labels    = { "app.kubernetes.io/managed-by" = "terraform" }
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = each.value.role
  }
  subject {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Group"
    name      = each.value.group
  }
}

resource "kubernetes_service_account_v1" "ci" {
  count = var.create_ci_service_account ? 1 : 0

  metadata {
    name      = "ci-deployer"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
    labels    = { "app.kubernetes.io/managed-by" = "terraform" }
  }
  automount_service_account_token = false
}

resource "kubernetes_role_binding_v1" "ci" {
  count = var.create_ci_service_account ? 1 : 0

  metadata {
    name      = "ci-deployer-edit"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = "edit"
  }
  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.ci[0].metadata[0].name
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }
}

# Default deny all ingress; allow traffic from the namespace itself and from
# explicitly listed namespaces (ingress controller, monitoring scrapes).
resource "kubernetes_network_policy_v1" "default_deny_ingress" {
  metadata {
    name      = "default-deny-ingress"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }
  spec {
    pod_selector {}
    policy_types = ["Ingress"]
  }
}

resource "kubernetes_network_policy_v1" "allow_ingress" {
  metadata {
    name      = "allow-same-namespace-and-platform"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }
  spec {
    pod_selector {}
    policy_types = ["Ingress"]

    ingress {
      from {
        pod_selector {}
      }
      dynamic "from" {
        for_each = var.allowed_ingress_namespaces
        content {
          namespace_selector {
            match_labels = { "kubernetes.io/metadata.name" = from.value }
          }
        }
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "restrict_egress" {
  count = var.restrict_egress ? 1 : 0

  metadata {
    name      = "restrict-egress"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }
  spec {
    pod_selector {}
    policy_types = ["Egress"]

    # DNS to kube-dns / CoreDNS
    egress {
      to {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "kube-system" }
        }
        pod_selector {
          match_labels = { "k8s-app" = "kube-dns" }
        }
      }
      ports {
        port     = "53"
        protocol = "UDP"
      }
      ports {
        port     = "53"
        protocol = "TCP"
      }
    }

    egress {
      to {
        pod_selector {}
      }
    }

    dynamic "egress" {
      for_each = length(var.egress_cidrs) > 0 ? [1] : []
      content {
        dynamic "to" {
          for_each = var.egress_cidrs
          content {
            ip_block {
              cidr = to.value
            }
          }
        }
      }
    }
  }
}

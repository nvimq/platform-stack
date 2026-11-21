# Unit tests: `terraform test` with a mocked kubernetes provider.
# No cluster is needed; plan-only runs assert the configuration we would send.
mock_provider "kubernetes" {}

variables {
  name             = "payments-prod"
  team             = "payments"
  environment      = "prod"
  admin_groups     = ["payments-leads"]
  developer_groups = ["payments-devs"]
  viewer_groups    = ["sre", "qa"]
}

run "namespace_labels_and_pod_security" {
  command = plan

  assert {
    condition     = kubernetes_namespace_v1.this.metadata[0].name == "payments-prod"
    error_message = "namespace name not propagated"
  }
  assert {
    condition     = kubernetes_namespace_v1.this.metadata[0].labels["pod-security.kubernetes.io/enforce"] == "restricted"
    error_message = "prod namespaces must enforce the restricted Pod Security Standard"
  }
  assert {
    condition     = kubernetes_namespace_v1.this.metadata[0].labels["platform.nvimq.dev/team"] == "payments"
    error_message = "team label missing"
  }
}

run "non_prod_uses_baseline" {
  command = plan

  variables {
    name        = "payments-dev"
    environment = "dev"
  }

  assert {
    condition     = kubernetes_namespace_v1.this.metadata[0].labels["pod-security.kubernetes.io/enforce"] == "baseline"
    error_message = "dev namespaces should enforce baseline"
  }
}

run "quota_and_limit_range" {
  command = plan

  assert {
    condition     = kubernetes_resource_quota_v1.this.spec[0].hard["limits.memory"] == "16Gi"
    error_message = "default memory limit quota changed unexpectedly"
  }
  assert {
    condition     = kubernetes_resource_quota_v1.this.spec[0].hard["pods"] == "50"
    error_message = "pods quota must be rendered as a string"
  }
  assert {
    condition     = kubernetes_limit_range_v1.this.spec[0].limit[0].default_request["cpu"] == "100m"
    error_message = "LimitRange must default container CPU requests"
  }
}

run "rbac_bindings_per_group" {
  command = plan

  assert {
    condition     = length(kubernetes_role_binding_v1.groups) == 4
    error_message = "expected one RoleBinding per group (1 admin + 1 edit + 2 view)"
  }
  assert {
    condition     = kubernetes_role_binding_v1.groups["edit-payments-devs"].role_ref[0].name == "edit"
    error_message = "developers must get the edit ClusterRole"
  }
  assert {
    condition     = kubernetes_role_binding_v1.groups["view-sre"].subject[0].kind == "Group"
    error_message = "bindings must target IdP groups"
  }
  assert {
    condition     = output.role_bindings["admin-payments-leads"] == "admin"
    error_message = "role_bindings output wrong"
  }
}

run "ci_service_account_toggle" {
  command = plan

  variables {
    create_ci_service_account = false
  }

  assert {
    condition     = length(kubernetes_service_account_v1.ci) == 0 && length(kubernetes_role_binding_v1.ci) == 0
    error_message = "CI service account must be optional"
  }
  assert {
    condition     = output.ci_service_account == null
    error_message = "output must be null when the SA is disabled"
  }
}

run "network_policies_default" {
  command = plan

  assert {
    condition     = kubernetes_network_policy_v1.default_deny_ingress.spec[0].policy_types[0] == "Ingress"
    error_message = "default deny ingress policy missing"
  }
  assert {
    # 1 same-namespace peer + 2 platform namespaces
    condition     = length(kubernetes_network_policy_v1.allow_ingress.spec[0].ingress[0].from) == 3
    error_message = "allow policy must include same-namespace and platform namespaces"
  }
  assert {
    condition     = length(kubernetes_network_policy_v1.restrict_egress) == 0
    error_message = "egress must be open by default"
  }
}

run "restricted_egress" {
  command = plan

  variables {
    restrict_egress = true
    egress_cidrs    = ["10.20.0.0/16", "10.30.5.10/32"]
  }

  assert {
    # DNS rule + same-namespace rule + CIDR rule
    condition     = length(kubernetes_network_policy_v1.restrict_egress[0].spec[0].egress) == 3
    error_message = "expected DNS, same-namespace and CIDR egress rules"
  }
  assert {
    condition     = kubernetes_network_policy_v1.restrict_egress[0].spec[0].egress[2].to[1].ip_block[0].cidr == "10.30.5.10/32"
    error_message = "egress CIDRs not rendered"
  }
}

run "rejects_invalid_name" {
  command = plan

  variables {
    name = "Payments_Prod"
  }

  expect_failures = [var.name]
}

run "rejects_unknown_environment" {
  command = plan

  variables {
    environment = "qa"
  }

  expect_failures = [var.environment]
}

run "rejects_bad_cidr" {
  command = plan

  variables {
    restrict_egress = true
    egress_cidrs    = ["10.0.0.0/33"]
  }

  expect_failures = [var.egress_cidrs]
}

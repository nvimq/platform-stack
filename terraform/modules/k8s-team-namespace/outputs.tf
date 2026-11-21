output "namespace" {
  description = "Created namespace name."
  value       = kubernetes_namespace_v1.this.metadata[0].name
}

output "ci_service_account" {
  description = "Name of the CI deployer ServiceAccount, or null."
  value       = var.create_ci_service_account ? kubernetes_service_account_v1.ci[0].metadata[0].name : null
}

output "role_bindings" {
  description = "Map of RoleBinding name => ClusterRole bound to an IdP group."
  value       = { for k, v in local.role_bindings : k => v.role }
}

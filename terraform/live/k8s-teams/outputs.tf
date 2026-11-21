output "namespaces" {
  description = "Team => namespace."
  value       = { for k, m in module.team : k => m.namespace }
}

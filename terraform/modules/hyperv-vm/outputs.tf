output "name" {
  description = "VM name."
  value       = hyperv_machine_instance.this.name
}

output "vhdx_path" {
  description = "Path of the VM's differencing disk on the host."
  value       = hyperv_vhd.os.path
}

output "ip_addresses" {
  description = "IP addresses reported by the guest integration services."
  value       = flatten([for nic in hyperv_machine_instance.this.network_adaptors : nic.ip_addresses])
}

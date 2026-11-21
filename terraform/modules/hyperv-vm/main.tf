# ILLUSTRATIVE: validated with `terraform validate` + tflint only. Not applied
# against a real Hyper-V host from this repo (no Windows host available).
#
# The provider talks WinRM to the Hyper-V host and runs PowerShell (New-VHD,
# New-VM, Set-VMNetworkAdapterVlan, ...). Configure it in the root module:
#
#   provider "hyperv" {
#     host     = "hv01.corp.example"
#     port     = 5986
#     https    = true
#     user     = var.hyperv_user          # prefer Kerberos in a domain
#     password = var.hyperv_password
#   }

locals {
  vhdx_path = "${var.vm_storage_path}\\${var.name}.vhdx"
}

# Differencing disk on top of a sysprepped golden image: fast to create,
# small on disk. The template must never change while children exist.
resource "hyperv_vhd" "os" {
  path        = local.vhdx_path
  parent_path = var.template_vhdx_path
  vhd_type    = "Differencing"
}

resource "hyperv_machine_instance" "this" {
  name                 = var.name
  generation           = 2
  processor_count      = var.processor_count
  dynamic_memory       = var.dynamic_memory
  static_memory        = !var.dynamic_memory
  memory_startup_bytes = var.memory_startup_mb * 1024 * 1024
  memory_minimum_bytes = var.dynamic_memory ? 512 * 1024 * 1024 : null
  memory_maximum_bytes = var.dynamic_memory ? var.memory_maximum_mb * 1024 * 1024 : null
  checkpoint_type      = "Production"
  notes                = var.notes
  state                = "Running"

  automatic_start_action = "StartIfRunning"
  automatic_start_delay  = 30
  automatic_stop_action  = "ShutDown"

  integration_services = {
    "Guest Service Interface" = true
    "Heartbeat"               = true
    "Key-Value Pair Exchange" = true
    "Shutdown"                = true
    "Time Synchronization"    = false # domain members sync from the DC hierarchy instead
    "VSS"                     = true
  }

  vm_firmware {
    enable_secure_boot   = "On"
    secure_boot_template = var.secure_boot_template
    boot_order {
      boot_type           = "HardDiskDrive"
      controller_number   = 0
      controller_location = 0
    }
  }

  vm_processor {
    expose_virtualization_extensions = false
    enable_host_resource_protection  = true
  }

  network_adaptors {
    name         = "nic0"
    switch_name  = var.switch_name
    vlan_access  = var.vlan_id > 0
    vlan_id      = var.vlan_id
    dhcp_guard   = "On"
    router_guard = "On"
    wait_for_ips = true
  }

  hard_disk_drives {
    controller_type     = "Scsi"
    controller_number   = 0
    controller_location = 0
    path                = hyperv_vhd.os.path
  }
}

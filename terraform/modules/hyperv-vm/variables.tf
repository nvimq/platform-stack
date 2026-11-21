variable "name" {
  description = "VM name (also used for the VHDX file name)."
  type        = string
}

variable "template_vhdx_path" {
  description = "Sysprepped golden image on the Hyper-V host, e.g. D:\\Templates\\ws2022-core.vhdx."
  type        = string
}

variable "vm_storage_path" {
  description = "Folder on the host for VM disks, e.g. D:\\Hyper-V\\Virtual Hard Disks."
  type        = string
}

variable "switch_name" {
  description = "Existing external vSwitch (created by the Ansible hyperv_host role)."
  type        = string
  default     = "External"
}

variable "vlan_id" {
  description = "Access VLAN for the VM NIC; 0 = untagged."
  type        = number
  default     = 0
}

variable "processor_count" {
  description = "vCPUs."
  type        = number
  default     = 2
}

variable "memory_startup_mb" {
  description = "Startup RAM in MB."
  type        = number
  default     = 4096
}

variable "dynamic_memory" {
  description = "Enable Dynamic Memory (avoid for SQL Server / Exchange)."
  type        = bool
  default     = true
}

variable "memory_maximum_mb" {
  description = "Upper bound for Dynamic Memory."
  type        = number
  default     = 8192
}

variable "secure_boot_template" {
  description = "MicrosoftWindows for Windows guests, MicrosoftUEFICertificateAuthority for Linux."
  type        = string
  default     = "MicrosoftWindows"

  validation {
    condition     = contains(["MicrosoftWindows", "MicrosoftUEFICertificateAuthority", "OpenSourceShieldedVM"], var.secure_boot_template)
    error_message = "Unsupported secure boot template."
  }
}

variable "notes" {
  description = "Free-form VM notes (owner, ticket, purpose)."
  type        = string
  default     = "managed by terraform"
}

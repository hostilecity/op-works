# cloud-init for VMs cloned from the Packer template (FR-0.2, #13). Hand-written.
# Instance files pass local.cloud_init["<name>"] to the vm module's guestinfo input.

variable "admin_user" {
  description = "Account cloud-init creates on new VMs; the existing VMs use the same name."
  type        = string
  default     = "engineer"
}

variable "admin_ssh_public_keys" {
  description = "Public keys for admin_user on new VMs."
  type        = list(string)
  default     = []
}

locals {
  cloud_init_defaults = {
    admin_user   = var.admin_user
    ssh_keys     = var.admin_ssh_public_keys
    extra_runcmd = ""
  }
}

# An instance file passes, as the vm module's guestinfo input:
#   metadata = templatefile("${path.module}/templates/cloud-init-metadata.yaml.tftpl", { hostname = "<name>" })
#   userdata = templatefile("${path.module}/templates/cloud-init-userdata.yaml.tftpl",
#                           merge(local.cloud_init_defaults, { hostname = "<name>" }))
# spike.tf is the first example.

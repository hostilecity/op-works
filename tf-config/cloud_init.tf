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

variable "fleet_server_url" {
  description = "fleet-cmdb's private agent hostname, as in its install guide."
  type        = string
  default     = "https://fleet-vm.hostilecity.net"
}

variable "fleet_agent_version" {
  description = "fleet-agent release that new VMs install, for example 1.2.0. Pinned here, not chosen by the server."
  type        = string
  default     = null
}

variable "fleet_server_ca_file" {
  description = "Which Cloudflare Origin CA signed the server's certificate: cloudflare-origin-ecc.pem or cloudflare-origin-rsa.pem."
  type        = string
  default     = "cloudflare-origin-ecc.pem"
}

locals {
  cloud_init_defaults = {
    admin_user               = var.admin_user
    ssh_keys                 = var.admin_ssh_public_keys
    fleet_enroll_script_b64  = ""
    fleet_enroll_token_b64   = ""
  }

  # Enrollment script for fleet_agent_version; empty when no version is set.
  fleet_enroll_script_b64 = var.fleet_agent_version == null ? "" : base64encode(templatefile("${path.module}/templates/fleet-enroll.sh.tftpl", {
    version        = var.fleet_agent_version
    version_regex  = replace(var.fleet_agent_version, ".", "\\.")
    server_url     = var.fleet_server_url
    server_ca_file = var.fleet_server_ca_file
  }))
}

# An instance file passes, as the vm module's guestinfo input:
#   metadata = templatefile("${path.module}/templates/cloud-init-metadata.yaml.tftpl", { hostname = "<name>" })
#   userdata = templatefile("${path.module}/templates/cloud-init-userdata.yaml.tftpl",
#                           merge(local.cloud_init_defaults, { hostname = "<name>" }))
# spike.tf is the first example.

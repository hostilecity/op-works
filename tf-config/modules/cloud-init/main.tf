# Renders cloud-init metadata and user data for one VM cloned from the Packer template
# (FR-0.2). The output goes to modules/vm's guestinfo input.

variable "hostname" {
  type = string
}

variable "domain" {
  description = "The project's DNS zone; the VM's FQDN is <hostname>-vm.<domain>."
  type        = string
  default     = "hostilecity.net"
}

variable "admin_user" {
  type    = string
  default = "engineer"
}

variable "ssh_keys" {
  type    = list(string)
  default = []
}

variable "fleet_agent_version" {
  description = "fleet-agent release to install on first boot. Null skips enrollment."
  type        = string
  default     = null
}

variable "fleet_server_url" {
  type    = string
  default = "https://fleet-vm.hostilecity.net"
}

variable "fleet_server_ca_file" {
  description = "cloudflare-origin-ecc.pem or cloudflare-origin-rsa.pem, whichever signed the server's certificate."
  type        = string
  default     = "cloudflare-origin-ecc.pem"
}

variable "fleet_token" {
  description = "One-time fleet-cmdb pre-registration token. Null skips enrollment."
  type        = string
  default     = null
  sensitive   = true
}

locals {
  enroll = var.fleet_agent_version != null && var.fleet_token != null

  enroll_script = var.fleet_agent_version == null ? "" : templatefile("${path.module}/templates/fleet-enroll.sh.tftpl", {
    version        = var.fleet_agent_version
    version_regex  = replace(var.fleet_agent_version, ".", "\\.")
    server_url     = var.fleet_server_url
    server_ca_file = var.fleet_server_ca_file
  })
}

output "guestinfo" {
  sensitive = true
  value = {
    metadata = templatefile("${path.module}/templates/cloud-init-metadata.yaml.tftpl", { hostname = var.hostname })
    userdata = templatefile("${path.module}/templates/cloud-init-userdata.yaml.tftpl", {
      hostname                = var.hostname
      fqdn                    = "${var.hostname}-vm.${var.domain}"
      admin_user              = var.admin_user
      ssh_keys                = var.ssh_keys
      fleet_enroll_script_b64 = local.enroll ? base64encode(local.enroll_script) : ""
      fleet_enroll_token_b64  = local.enroll ? base64encode(var.fleet_token) : ""
    })
  }
}

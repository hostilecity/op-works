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
  description = "fleet-agent release to install on first boot, as 0.1.1 (the tag is agent-v0.1.1). Null skips enrollment."
  type        = string
  default     = null

  validation {
    condition     = var.fleet_agent_version == null || can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.fleet_agent_version))
    error_message = "fleet_agent_version is a bare version such as 0.1.1: no leading v (the script adds the agent-v tag prefix)."
  }
}

variable "fleet_server_url" {
  type    = string
  default = "https://fleet-vm.hostilecity.net"
}

variable "fleet_server_ca_file" {
  description = "cloudflare-origin-ecc.pem or cloudflare-origin-rsa.pem, whichever signed the server's certificate. A file name, not a path: the VM downloads it from fleet-cmdb's agent/trust/ at the release tag."
  type        = string
  default     = "cloudflare-origin-ecc.pem"

  validation {
    condition     = contains(["cloudflare-origin-ecc.pem", "cloudflare-origin-rsa.pem"], var.fleet_server_ca_file)
    error_message = "fleet_server_ca_file is the file name cloudflare-origin-ecc.pem or cloudflare-origin-rsa.pem, not a path on this machine."
  }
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

  # A token without an agent version would create the VM without enrolling it, and no error would say so (P2-REQUEST).
  precondition {
    condition     = var.fleet_token == null || var.fleet_agent_version != null
    error_message = "fleet_token is set but fleet_agent_version is null: set fleet_agent_version (shared.tfvars) so the VM enrolls."
  }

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

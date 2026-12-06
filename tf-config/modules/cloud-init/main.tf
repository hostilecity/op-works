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

variable "fleet_token" {
  description = "One-time fleet-cmdb pre-registration token. Null skips enrollment."
  type        = string
  default     = null
  sensitive   = true
}

variable "test_disk_gb" {
  description = "For the image test boot only (P3-GATES, ADR 0014): the disk size the root filesystem must grow to. Set, the VM verifies the agent release without enrolling and reports its gates through guestinfo."
  type        = number
  default     = null
}

locals {
  enroll = var.fleet_agent_version != null && var.fleet_token != null
  test   = var.test_disk_gb != null

  enroll_script = var.fleet_agent_version == null ? "" : templatefile("${path.module}/templates/fleet-enroll.sh.tftpl", {
    version       = var.fleet_agent_version
    version_regex = replace(var.fleet_agent_version, ".", "\\.")
    server_url    = var.fleet_server_url
    verify_only   = local.test
  })
}

output "guestinfo" {
  sensitive = true

  # A token without an agent version would create the VM without enrolling it, and no error would say so (P2-REQUEST).
  precondition {
    condition     = !(local.test && var.fleet_token != null)
    error_message = "A test boot (test_disk_gb) verifies the agent release and never enrolls: give it no fleet_token."
  }

  precondition {
    condition     = var.fleet_token == null || var.fleet_agent_version != null
    error_message = "fleet_token is set but fleet_agent_version is null: set fleet_agent_version (tf-config/generated/fleet_agent.tfvars, Settings, Fleet agent) so the VM enrolls."
  }

  value = {
    metadata = templatefile("${path.module}/templates/cloud-init-metadata.yaml.tftpl", { hostname = var.hostname })
    userdata = templatefile("${path.module}/templates/cloud-init-userdata.yaml.tftpl", {
      hostname                = var.hostname
      fqdn                    = "${var.hostname}-vm.${var.domain}"
      admin_user              = var.admin_user
      ssh_keys                = var.ssh_keys
      fleet_enroll_script_b64 = local.enroll || local.test ? base64encode(local.enroll_script) : ""
      fleet_enroll_token_b64  = local.enroll ? base64encode(var.fleet_token) : ""
      test_script_b64 = local.test ? base64encode(templatefile("${path.module}/templates/test-boot.sh.tftpl", {
        disk_gb       = coalesce(var.test_disk_gb, 0)
        agent_version = var.fleet_agent_version == null ? "" : var.fleet_agent_version
      })) : ""
    })
  }
}

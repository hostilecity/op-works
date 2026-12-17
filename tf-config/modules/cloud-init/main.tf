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
  description = "For the image test boot only: the fleet-agent release it verifies, as 0.1.1 (the tag is agent-v0.1.1). A VM gets the agent from the worker's Ansible run (FLEET-AGENT-SERVICE), never at first boot."
  type        = string
  default     = null

  validation {
    condition     = var.fleet_agent_version == null || can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.fleet_agent_version))
    error_message = "fleet_agent_version is a bare version such as 0.1.1: no leading v (the script adds the agent-v tag prefix)."
  }
}

variable "fleet_server_url" {
  description = "For the image test boot only: where it downloads the release it verifies."
  type        = string
  default     = "https://fleet-vm.hostilecity.net"
}

# Deprecated (FLEET-AGENT-SERVICE): ignored. Kept so a request's branch from before the change, which still passes it,
# validates; drop it once no such branch is open.
variable "fleet_token" {
  description = "Unused: the fleet agent is installed by the worker's Ansible run, never at first boot."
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
  test = var.test_disk_gb != null

  verify_script = local.test && var.fleet_agent_version != null ? templatefile("${path.module}/templates/fleet-verify.sh.tftpl", {
    version       = var.fleet_agent_version
    version_regex = replace(var.fleet_agent_version, ".", "\\.")
    server_url    = var.fleet_server_url
  }) : ""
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
      fleet_verify_script_b64 = local.verify_script == "" ? "" : base64encode(local.verify_script)
      test_script_b64 = local.test ? base64encode(templatefile("${path.module}/templates/test-boot.sh.tftpl", {
        disk_gb       = coalesce(var.test_disk_gb, 0)
        agent_version = var.fleet_agent_version == null ? "" : var.fleet_agent_version
      })) : ""
    })
  }
}

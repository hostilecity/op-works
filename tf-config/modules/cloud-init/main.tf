# Renders cloud-init metadata and user data for one VM cloned from the Packer template
# (FR-0.2). The output goes to modules/vm's guestinfo input.

variable "hostname" {
  type = string
}

variable "dns_name" {
  description = "The VM's name in DNS when it isn't <hostname>-vm (INSTANCE-RENAME), as modules/vm's dns_name."
  type        = string
  default     = null
}

variable "domain" {
  description = "The VM's DNS zone; its FQDN is <dns_name>.<domain>."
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

variable "test_reach" {
  description = "For the image build's network check only: hosts, as <name or IPv4 address>:<port>, that the VM tries to reach over TCP. It reports the ones it can't, and leaves the agent release alone."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for target in var.test_reach : can(regex("^[a-z0-9][a-z0-9.-]*:[0-9]{1,5}$", target))])
    error_message = "Each of test_reach is <name or IPv4 address>:<port>."
  }
}

variable "test_baseline" {
  description = "For the image test boot only (UBI-GATES): the script that compares the VM with its image family's baseline, and that baseline as JSON. Null: the report has no baseline gate."
  type        = object({ script = string, expected = string })
  default     = null
}

variable "volumes" {
  description = "The instance's volumes at creation, by name, each with its SCSI unit (VOLUME-DISKS, ADR 0017): at first boot each is formatted only when blank, mounted by label at /srv/<name> with nofail, and grown to its disk, by the script the volumes Ansible step runs later."
  type        = map(number)
  default     = {}
  nullable    = false

  validation {
    condition     = alltrue([for name, unit in var.volumes : can(regex("^[a-z](?:[a-z0-9-]{0,10}[a-z0-9])?$", name)) && unit == floor(unit) && ((unit >= 1 && unit <= 6) || (unit >= 8 && unit <= 15))])
    error_message = "Each volume is a name of 1 to 12 lower case letters, digits and hyphens, starting with a letter and not ending with a hyphen, at a whole SCSI unit from 1 to 6 or 8 to 15, as modules/vm takes them."
  }
}

locals {
  test = var.test_disk_gb != null

  # The volumes step's own script (ansible/roles/volumes), so first boot and later runs do the same.
  volume_script_b64 = length(var.volumes) > 0 ? filebase64("${path.module}/../../../ansible/roles/volumes/files/opw-volume.sh") : ""

  verify_script = local.test && var.fleet_agent_version != null ? templatefile("${path.module}/templates/fleet-verify.sh.tftpl", {
    version       = var.fleet_agent_version
    version_regex = replace(var.fleet_agent_version, ".", "\\.")
    server_url    = var.fleet_server_url
  }) : ""

  # Compressed below: what the host gives the guest in one value has a limit of 64 KB.
  baseline = local.test ? var.test_baseline : null
}

output "guestinfo" {
  sensitive = true

  value = {
    metadata = templatefile("${path.module}/templates/cloud-init-metadata.yaml.tftpl", { hostname = var.hostname })
    userdata = templatefile("${path.module}/templates/cloud-init-userdata.yaml.tftpl", {
      hostname                = var.hostname
      fqdn                    = "${coalesce(var.dns_name, "${var.hostname}-vm")}.${var.domain}"
      admin_user              = var.admin_user
      ssh_keys                = var.ssh_keys
      fleet_verify_script_b64 = local.verify_script == "" ? "" : base64encode(local.verify_script)
      baseline_script_gz      = local.baseline == null ? "" : base64gzip(local.baseline.script)
      baseline_expected_gz    = local.baseline == null ? "" : base64gzip(local.baseline.expected)
      volume_script_b64       = local.volume_script_b64
      volumes                 = [for name, unit in var.volumes : { name = name, unit = unit }]
      test_script_b64 = local.test ? base64encode(templatefile("${path.module}/templates/test-boot.sh.tftpl", {
        disk_gb       = coalesce(var.test_disk_gb, 0)
        agent_version = var.fleet_agent_version == null ? "" : var.fleet_agent_version
        reach         = join(" ", var.test_reach)
        baseline      = local.baseline == null ? "" : "yes"
      })) : ""
    })
  }
}

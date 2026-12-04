# Instance: console (project platform)
# The Homelab Cloud console's own VM (P1-DEPLOY, OQ-4): Kamal runs its web and worker containers here, beside their
# PostgreSQL container (ansible/group_vars/console.yml). Hand-written in the shape the console will generate (ADR 0004).
#
# Protected: the console refuses any plan that destroys this VM (enforced when plans are reviewed, P2-APPROVE-APPLY).
# Destroying it by hand loses the console's database, so take a backup first.
#
# On the protected network, beside lb, whose tunnel connector reaches it. 4 GB: during a deploy two web containers
# (512 MB cap each) and two workers (1 GB cap each) overlap, beside PostgreSQL. 60 GB: the worker's volume holds
# provider plugin caches and run workspaces.

variable "console_image_ovf" {
  description = "Absolute path to the Packer image (images/output/<version>/<version>.ova) the console VM was created from. Keep it as it was at creation: another path shows a change to the VM in every plan."
  type        = string
}

variable "console_fleet_token" {
  description = "One-time fleet-cmdb pre-registration token for the console VM's agent. Null skips enrollment; used only at creation. The console module declares fleet_agent = true: give a token whenever the VM is created, or change that (P1-AGENTS)."
  type        = string
  default     = null
  sensitive   = true
}

module "console_cloud_init" {
  source = "../../modules/cloud-init"

  hostname             = "console"
  admin_user           = var.admin_user
  ssh_keys             = var.admin_ssh_public_keys
  fleet_agent_version  = var.fleet_agent_version
  fleet_server_url     = var.fleet_server_url
  fleet_server_ca_file = var.fleet_server_ca_file
  fleet_token          = var.console_fleet_token
}

module "console" {
  source = "../../modules/vm"

  name        = "console"
  placement   = module.placement.placement
  network_id  = module.placement.network_ids.protected
  num_cpus    = 2
  memory      = 4096
  disk_gb     = 60
  guest_id    = "debian11_64Guest"
  ovf_path    = var.console_image_ovf
  zone_id     = var.cloudflare_zone_id
  guestinfo   = module.console_cloud_init.guestinfo
  fleet_agent = true
}

output "console-ipv4" {
  value = module.console.ipv4
}

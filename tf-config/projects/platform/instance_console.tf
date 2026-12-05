# Instance: console (project platform)
# The Homelab Cloud console's own VM (P1-DEPLOY, OQ-4): Kamal runs its web and worker containers here, beside their
# PostgreSQL container (ansible/group_vars/console.yml). Hand-written; imported without its source OVF (#102), so
# recreating it means a new instance file from the current image.
#
# Protected: the console refuses any plan that destroys this VM (enforced when plans are reviewed, P2-APPROVE-APPLY).
# Destroying it by hand loses the console's database, so take a backup first.
#
# On the protected network, beside lb, whose tunnel connector reaches it. 4 GB: during a deploy two web containers
# (512 MB cap each) and two workers (1 GB cap each) overlap, beside PostgreSQL. 60 GB: the worker's volume holds
# provider plugin caches and run workspaces.

module "console" {
  source = "../../modules/vm/imported"

  name        = "console"
  placement   = module.placement.placement
  network_id  = module.placement.network_ids.protected
  num_cpus    = 2
  memory      = 4096
  disk_gb     = 60
  guest_id    = "debian11_64Guest"
  zone_id     = var.cloudflare_zone_id
  fleet_agent = true
}

output "console-ipv4" {
  value = module.console.ipv4
}

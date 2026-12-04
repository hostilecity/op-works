# Instance: shadetree (project shadetree)
# Hand-written in the shape the console will generate (ADR 0004). From P2-GENERATED on,
# instance_*.tf files are generated; do not hand-edit them then.

module "shadetree" {
  source = "../../modules/vm"

  name        = "shadetree"
  placement   = module.placement.placement
  network_id  = module.placement.network_ids.public
  num_cpus    = 1
  memory      = 4096 # two app containers (1 GB cap each) run during a Kamal deploy, beside Postgres
  disk_gb     = 40
  guest_id    = "debian11_64Guest"
  ovf_path    = var.local_ovf_path
  zone_id     = var.cloudflare_zone_id
  fleet_agent = true
}

output "shadetree-ipv4" {
  value = module.shadetree.ipv4
}

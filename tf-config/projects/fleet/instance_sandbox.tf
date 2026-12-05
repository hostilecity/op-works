# Instance: sandbox (project fleet)
# Hand-written in the shape the console will generate (ADR 0004). From P2-GENERATED on,
# instance_*.tf files are generated; do not hand-edit them then.

module "sandbox" {
  source = "../../modules/vm/imported"

  name        = "sandbox"
  placement   = module.placement.placement
  network_id  = module.placement.network_ids.public
  num_cpus    = 1
  memory      = 2048
  disk_gb     = 20
  guest_id    = "debian11_64Guest"
  zone_id     = var.cloudflare_zone_id
  fleet_agent = true
}

output "sandbox-ipv4" {
  value = module.sandbox.ipv4
}

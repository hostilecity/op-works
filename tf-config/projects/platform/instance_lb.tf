# Instance: lb (project platform)
# Hand-written in the shape the console will generate (ADR 0004). From P2-GENERATED on,
# instance_*.tf files are generated; do not hand-edit them then.

module "lb" {
  source = "../../modules/vm/imported"

  name        = "lb"
  placement   = module.placement.placement
  network_id  = module.placement.network_ids.protected
  num_cpus    = 1
  memory      = 1024
  disk_gb     = 20
  guest_id    = "debian11_64Guest"
  zone_id     = var.cloudflare_zone_id
  dns_name    = "lb"
  fleet_agent = true
}

output "loadbalancer-ipv4" {
  value = module.lb.ipv4
}

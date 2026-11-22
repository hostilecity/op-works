# Instance: sandbox
# Written by hand in P0-VM-MODULE (#11) in the shape the console will generate (ADR 0004).
# From P2-GENERATED on, files named instance_*.tf are generated; do not hand-edit them then.

module "sandbox" {
  source = "./modules/vm"

  name       = "sandbox"
  placement  = local.vsphere_placement
  network_id = data.vsphere_network.public.id
  num_cpus   = 1
  memory     = 2048
  disk_gb    = 20
  guest_id   = "debian11_64Guest"
  ovf_path   = var.local_ovf_path
  zone_id    = var.cloudflare_zone_id
}

moved {
  from = vsphere_virtual_machine.sandbox
  to   = module.sandbox.vsphere_virtual_machine.this
}

moved {
  from = cloudflare_record.sandbox-vm
  to   = module.sandbox.cloudflare_record.this
}

output "sandbox-ipv4" {
  value = module.sandbox.ipv4
}

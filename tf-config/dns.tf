resource "cloudflare_record" "loadbalancer" {
  zone_id = var.cloudflare_zone_id
  name    = "lb"
  content = vsphere_virtual_machine.loadbalancer.default_ip_address
  type    = "A"
  ttl     = 3600
}
#
# resource "cloudflare_record" "database" {
#   zone_id = var.cloudflare_zone_id
#   name    = "db"
#   content   = vsphere_virtual_machine.database.default_ip_address
#   type    = "A"
#   ttl     = 3600
# }
#
# resource "cloudflare_record" "application" {
#   count = length(vsphere_virtual_machine.application)
#   zone_id = var.cloudflare_zone_id
#   name    = vsphere_virtual_machine.application[count.index].name
#   content   = vsphere_virtual_machine.application[count.index].default_ip_address
#   type    = "A"
#   ttl     = 3600
# }

resource "cloudflare_record" "security-vm" {
  zone_id = var.cloudflare_zone_id
  name    = "${vsphere_virtual_machine.security.name}-vm"
  content = vsphere_virtual_machine.security.default_ip_address
  type    = "A"
  ttl     = 3600
}

resource "cloudflare_record" "fleet-vm" {
  zone_id = var.cloudflare_zone_id
  name    = "${vsphere_virtual_machine.fleet.name}-vm"
  content = vsphere_virtual_machine.fleet.default_ip_address
  type    = "A"
  ttl     = 3600
}

resource "cloudflare_record" "sandbox-vm" {
  zone_id = var.cloudflare_zone_id
  name    = "${vsphere_virtual_machine.sandbox.name}-vm"
  content = vsphere_virtual_machine.sandbox.default_ip_address
  type    = "A"
  ttl     = 3600
}

resource "cloudflare_record" "shadetree-vm" {
  zone_id = var.cloudflare_zone_id
  name    = "${vsphere_virtual_machine.shadetree.name}-vm"
  content = vsphere_virtual_machine.shadetree.default_ip_address
  type    = "A"
  ttl     = 3600
}

# getshadetree.com zone: internal addresses for the Shadetree app VMs.
# Public traffic for getshadetree.com / staging.getshadetree.com reaches these
# through the existing Cloudflare tunnel (managed outside this repo).

resource "cloudflare_record" "shadetree-app0" {
  zone_id = var.cloudflare_getshadetree_zone_id
  name    = "app0"
  content = vsphere_virtual_machine.shadetree-app0.default_ip_address
  type    = "A"
  ttl     = 3600
}

resource "cloudflare_record" "shadetree-staging-app0" {
  zone_id = var.cloudflare_getshadetree_zone_id
  name    = "staging-app0"
  content = vsphere_virtual_machine.shadetree-staging-app0.default_ip_address
  type    = "A"
  ttl     = 3600
}

# The same under the new name, moved as a rename would. With a DNS zone, the host is the renamed VM's record, so the
# alias table shows when OPNsense has its address.
locals {
  name  = "spike-new"
  hosts = { "spike-new" = { alias = "spike_new_host", host = var.dns_zone == null ? "192.0.2.11" : "spike-new-vm.${var.dns_zone}" } }
  ports = { "spike-new/https" = { alias = "spike_new_https" } }
}

moved {
  from = opnsense_firewall_alias.hosts["spike-old"]
  to   = opnsense_firewall_alias.hosts["spike-new"]
}

moved {
  from = opnsense_firewall_alias.ports["spike-old/https"]
  to   = opnsense_firewall_alias.ports["spike-new/https"]
}

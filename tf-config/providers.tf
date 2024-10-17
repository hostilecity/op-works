provider "vsphere" {
  vsphere_server       = var.vsphere_server
  user                 = var.vsphere_user
  password             = var.vsphere_password
  allow_unverified_ssl = true
  api_timeout          = 10
}

data "vsphere_datacenter" "datacenter" {
  name = "dc-01"
}

output "virtual_machines" {
  value = data.vsphere_datacenter.datacenter.virtual_machines
}
# Where and as whom come from the console's ESXi host networking integration, on the worker only (ADR 0003, ADR 0012):
# the server and user as -var, the password as TF_VAR_vsphere_password. By hand, tf-config/bin/tf reads them from the
# ignored terraform.tfvars, with op-works-net's credentials, not the VM account's.
provider "vsphere" {
  vsphere_server       = var.vsphere_server
  user                 = var.vsphere_user
  password             = var.vsphere_password
  allow_unverified_ssl = var.vsphere_allow_unverified_ssl
  api_timeout          = 10
}

# The host alone: op-works-net may read nothing else it doesn't need (modules/placement also looks up the datastore
# and the VM networks).
data "vsphere_datacenter" "datacenter" {
  name = "dc-01" # as modules/placement
}

data "vsphere_host" "host" {
  name          = "rack.hostilecity.local"
  datacenter_id = data.vsphere_datacenter.datacenter.id
}

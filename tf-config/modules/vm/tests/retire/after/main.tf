# The retire test's volumes file (VOLUME-DISKS, retire.tftest.hcl): the instance file gone, its volume declared alone at
# the same address, as Generated::VolumesFile writes it.
terraform {
  required_providers {
    vsphere = {
      source = "hashicorp/vsphere"
    }
  }
}

resource "vsphere_virtual_disk" "web_data" {
  size               = 10
  vmdk_path          = "volumes/web/data.vmdk"
  datacenter         = "dc-01"
  datastore          = "datastore1"
  type               = "thin"
  create_directories = true

  lifecycle {
    prevent_destroy = true
  }
}

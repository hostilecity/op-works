# The retire test's last step (retire.tftest.hcl): the volume without prevent_destroy, so the test can clean its stand-in
# state up, as a volume's Delete would.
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
}

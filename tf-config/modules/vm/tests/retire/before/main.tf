# The retire test's instance file (VOLUME-DISKS, retire.tftest.hcl): an instance with a volume, as Generated::InstanceFile
# writes it, with literal placement for the test's stand-in providers.
terraform {
  required_providers {
    vsphere = {
      source = "hashicorp/vsphere"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.0"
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

module "web" {
  source = "../../.."

  name             = "web"
  placement        = { datacenter_id = "dc", resource_pool_id = "pool", datastore_id = "ds", host_system_id = "host" }
  network_id       = "network"
  num_cpus         = 1
  memory           = 2048
  disk_gb          = 20
  disk_label       = "disk0"
  dns_zone         = null
  dns_record       = false
  enable_disk_uuid = true

  volume_units = {
    data = 1
  }
  volume_paths = {
    data = vsphere_virtual_disk.web_data.vmdk_path
  }
}

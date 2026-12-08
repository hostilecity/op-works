# VOLUMES-SPIKE (ADR 0017, OQ-10): does hashicorp/vsphere create, attach, grow and keep a standalone virtual disk on
# this standalone ESXi host, through a VM's replacement and destruction? A throwaway root the owner runs by hand with
# local state (docs/runbooks/volumes-spike.md), never from the console and never in the state bucket. Its answers
# decide how VOLUME-DISKS builds volumes into modules/vm.

terraform {
  required_providers {
    vsphere = {
      source  = "hashicorp/vsphere"
      version = "~> 2.12"
    }
  }
}

provider "vsphere" {
  vsphere_server       = var.vsphere_server
  user                 = var.vsphere_user
  password             = var.vsphere_password
  allow_unverified_ssl = var.allow_unverified_ssl
  api_timeout          = 10
}

module "placement" {
  source = "../modules/placement"
}

module "cloud_init" {
  source = "../modules/cloud-init"

  hostname   = "volume-spike"
  admin_user = var.admin_user
  ssh_keys   = var.admin_ssh_public_keys
}

# The volume: a disk of its own, outside any VM's folder, which nothing here may destroy.
resource "vsphere_virtual_disk" "data" {
  size               = var.volume_gb
  vmdk_path          = "volumes/spike/data.vmdk"
  datacenter         = var.datacenter
  datastore          = "datastore1"
  type               = "thin"
  create_directories = true

  lifecycle {
    prevent_destroy = true
  }
}

# Change generation (step 2) to replace the VM, as a rebuild would.
resource "terraform_data" "generation" {
  input = var.generation
}

resource "vsphere_virtual_machine" "spike" {
  name             = "volume-spike"
  datacenter_id    = module.placement.placement.datacenter_id
  resource_pool_id = module.placement.placement.resource_pool_id
  datastore_id     = module.placement.placement.datastore_id
  host_system_id   = module.placement.placement.host_system_id
  num_cpus         = 1
  memory           = 2048
  guest_id         = "debian11_64Guest"

  network_interface {
    network_id = module.placement.network_ids.public
  }

  ovf_deploy {
    local_ovf_path    = var.image_ovf
    disk_provisioning = "thin"
  }

  disk {
    label            = "disk0"
    size             = 20
    io_share_count   = 1000
    thin_provisioned = null
  }

  # The volume, attached: unit 1 on the first controller. Terraform must not delete it with the VM.
  disk {
    label        = "volume-data"
    attach       = true
    path         = vsphere_virtual_disk.data.vmdk_path
    datastore_id = module.placement.placement.datastore_id
    unit_number  = 1
  }

  extra_config = {
    "disk.EnableUUID"             = "TRUE"
    "guestinfo.metadata"          = base64encode(module.cloud_init.guestinfo.metadata)
    "guestinfo.metadata.encoding" = "base64"
    "guestinfo.userdata"          = base64encode(module.cloud_init.guestinfo.userdata)
    "guestinfo.userdata.encoding" = "base64"
  }

  lifecycle {
    replace_triggered_by = [terraform_data.generation]
    # As modules/vm: cloud-init clears the user data after first boot, and writing it back would restart the VM, which
    # would spoil step 3's "grows without a reboot" (review R159-2).
    ignore_changes = [extra_config]
  }
}

output "address" {
  value = vsphere_virtual_machine.spike.default_ip_address
}

# The image test boot (P3-GATES, FR-3.2, ADR 0014): one throwaway VM from a new build's OVA, with the cloud-init a new
# VM gets, in test mode. Only the worker runs this root, in a run's workspace with local state, and destroys the VM
# whatever the result. It is never in the state bucket and never applied from a pull request: the VM lives for minutes
# and nothing else depends on it (the exception ADR 0014 records to ADR 0001). No DNS record, and no enrollment: the
# agent release is downloaded and verified only.
#
# By hand, to find a VM a stopped worker left: the ESXi host client lists it as test-<image version>.

terraform {
  required_providers {
    vsphere = {
      source  = "hashicorp/vsphere"
      version = "~> 2.12"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.0"
    }
  }
}

provider "vsphere" {
  vsphere_server       = var.vsphere_server
  user                 = var.vsphere_user
  password             = var.vsphere_password
  allow_unverified_ssl = false
  api_timeout          = 10
}

# modules/vm declares the record's provider; the test VM has no record, so this token is never used.
provider "cloudflare" {
  api_token = var.cloudflare_api_token
}

module "placement" {
  source = "../modules/placement"

  tenant_port_group = var.image_network # looked up by name, as a tenant's is
}

locals {
  # What VMs on the network must reach, for a check of it (check_preseed): the installer's, and the test boot's when
  # there is a release to verify (modules/cloud-init's fleet-verify.sh). docs/runbooks/image-tenant.md lists the same.
  fleet       = regex("^https://(?P<host>[^/:]+)(?::(?P<port>[0-9]+))?", var.fleet_server_url)
  fleet_reach = var.fleet_agent_version == null ? [] : ["raw.githubusercontent.com:443", "${local.fleet.host}:${coalesce(local.fleet.port, "443")}"]
  reach       = var.check_preseed == null ? [] : concat([var.check_preseed], var.archives, local.fleet_reach)
}

module "cloud_init" {
  source = "../modules/cloud-init"

  hostname            = var.name
  admin_user          = var.admin_user
  ssh_keys            = var.admin_ssh_public_keys
  fleet_agent_version = var.fleet_agent_version
  fleet_server_url    = var.fleet_server_url
  test_disk_gb        = var.disk_gb
  test_reach          = local.reach
  test_baseline = var.baseline == null ? null : {
    script   = file("${path.module}/../../images/check-baseline.py")
    expected = jsonencode(yamldecode(file("${path.module}/../../images/baselines/${var.baseline}.yml")))
  }
}

module "vm" {
  source = "../modules/vm"

  name       = var.name
  guest_id   = var.guest_id
  placement  = module.placement.placement
  network_id = var.image_network == null ? module.placement.network_ids.protected : module.placement.tenant_network_id # the build VM's
  num_cpus   = 1
  memory     = 2048
  disk_gb    = var.disk_gb
  disk_label = "disk0"
  ovf_path   = var.image_ovf
  dns_zone   = null
  dns_record = false
  guestinfo  = module.cloud_init.guestinfo
}

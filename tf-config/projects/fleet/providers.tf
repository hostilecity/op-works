provider "vsphere" {
  vsphere_server       = var.vsphere_server
  user                 = var.vsphere_user
  password             = var.vsphere_password
  allow_unverified_ssl = var.vsphere_allow_unverified_ssl
  api_timeout          = 10
}

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}

# A legacy tenant's root (ADR 0023): its VMs are on the legacy networks, and it never gets a tenant's port group.
module "placement" {
  source = "../../modules/placement"
}

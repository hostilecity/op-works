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

module "placement" {
  source = "../../modules/placement"

  # The tenant's port group once its interface is assigned (ADR 0021); VMs in the tenant use tenant_network_id.
  tenant_port_group = try(var.tenants["shadetree"].interface, null) == null ? null : var.tenants["shadetree"].name
}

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

  # The project's ADR 0021 tenant's port group once its interface is assigned: VMs requested or moved into that tenant
  # use tenant_network_id. It stays until TENANT-CREATE's hand edit removes it with the tenants variable (ADR 0023 point 1).
  tenant_port_group = try(var.tenants["homealert"].interface, null) == null ? null : var.tenants["homealert"].name
}

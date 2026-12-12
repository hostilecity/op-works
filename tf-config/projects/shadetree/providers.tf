# shadetree's VM (instance_shadetree.tf, generated since its conversion) has 4 GB: two app containers (1 GB cap each)
# run during a Kamal deploy, beside PostgreSQL.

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
}

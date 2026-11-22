provider "vsphere" {
  vsphere_server       = var.vsphere_server
  user                 = var.vsphere_user
  password             = var.vsphere_password
  allow_unverified_ssl = true
  api_timeout          = 10
}

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}

module "placement" {
  source = "../../modules/placement"
}

# The console's own VM (instance_console.tf, generated since its conversion): Kamal runs the console's web and worker
# containers there, beside their PostgreSQL container (instance_console.services.yml). It was imported without its
# source OVF (#102), so recreating it means a new instance file from the current image. The console marks it protected
# and refuses any plan that destroys it; destroying it by hand loses the console's database, so take a backup first.
# 4 GB: during a deploy two web containers (512 MB cap each) and two workers (1 GB cap each) overlap, beside
# PostgreSQL. 60 GB: the worker's volume holds provider plugin caches and run workspaces.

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

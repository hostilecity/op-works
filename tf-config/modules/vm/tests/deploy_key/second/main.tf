# First boot's data as an instance's file asks for it (console/app/services/generated/instance_file.rb), with its deploy key in the file beside this one.
variable "admin_ssh_public_keys" {
  type    = list(string)
  default = ["ssh-ed25519 AAAAOWNER laptop"]
}

module "web_cloud_init" {
  source = "../../../../cloud-init"

  hostname = "web"
  domain   = "example.net"
  ssh_keys = concat(var.admin_ssh_public_keys, [for key in fileset(path.module, "instance_web.deploy.pub") : trimspace(file("${path.module}/${key}"))])
}

output "guestinfo" {
  value     = module.web_cloud_init.guestinfo
  sensitive = true
}

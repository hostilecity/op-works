variable "vsphere_server" {
  type      = string
  sensitive = true
}

variable "vsphere_user" {
  type      = string
  sensitive = true
}

variable "vsphere_password" {
  type      = string
  sensitive = true
}

variable "cloudflare_api_token" {
  type      = string
  sensitive = true
}

variable "name" {
  description = "test-<image version>: the throwaway VM's name and hostname."
  type        = string
}

variable "image_ovf" {
  description = "The build's OVA on the worker's volume."
  type        = string
}

variable "disk_gb" {
  description = "Bigger than the image's 10 GB disk, so the test proves the root filesystem grows."
  type        = number
  default     = 20
}

variable "admin_user" {
  type    = string
  default = "engineer"
}

variable "fleet_agent_version" {
  description = "The release to verify, from tf-config/generated/fleet_agent.tfvars."
  type        = string
  default     = null
}

variable "fleet_server_url" {
  type    = string
  default = "https://fleet-vm.hostilecity.net"
}

# shared.tfvars is passed too, for the fleet settings; its other values are declared so Terraform doesn't warn.
variable "cloudflare_zone_id" {
  type    = string
  default = null
}

variable "admin_ssh_public_keys" {
  description = "Not given to the test VM: nobody signs in to it."
  type        = list(string)
  default     = []
}

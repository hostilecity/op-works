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

variable "image_network" {
  description = "The port group the VM is on, as the image's build VM: the worker's IMAGE_BUILD_NETWORK. Null: the legacy protected one, beside the console host (owner, 2026-12-08)."
  type        = string
  default     = null
}

variable "check_preseed" {
  description = "Set, the VM only checks what it can reach from its network, before a build: the preseed server, as <address>:<port>."
  type        = string
  default     = null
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
  description = "The release to verify: the latest fleet-cmdb serves, which the console's image build passes."
  type        = string
  default     = null
}

variable "fleet_server_url" {
  type    = string
  default = "https://fleet-vm.hostilecity.net"
}

# shared.tfvars is passed too, for the fleet settings; its other values are declared so Terraform doesn't warn.
variable "admin_ssh_public_keys" {
  description = "Given to the test VM as to any new VM, so its user data is a real one, and the owner can look inside one left behind."
  type        = list(string)
  default     = []
}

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

variable "guest_id" {
  description = "The vSphere guest OS ID of the image's family (console/config/image_families.yml). The default is Debian's."
  type        = string
  default     = "debian11_64Guest"
}

variable "baseline" {
  description = "The image's family (console/config/image_families.yml): the VM is compared with images/baselines/<family>.yml, the baseline gate. Null: it isn't."
  type        = string
  default     = null

  validation {
    condition     = var.baseline == null || can(regex("^[a-z][a-z0-9]{1,15}$", var.baseline))
    error_message = "baseline is an image family's key, such as ubuntu2604."
  }
}

variable "archives" {
  description = "Where the family's installer and apt get their packages, as <host>:<port>, for a check of the network (check_preseed). The default is Debian's."
  type        = list(string)
  default     = ["deb.debian.org:80"]
}

variable "disk_gb" {
  description = "Bigger than the image's disk (10 GB for Debian, 15 for Ubuntu), so the test proves the root filesystem grows."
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

# The same in source/, target/ and forget/, so one spike.tfvars serves all three and a later plan never quietly drops a
# value (docs/runbooks/tenant-move-spike.md). A root ignores the values it doesn't use.

# Credentials, from the ignored tf-config/terraform.tfvars, as the project roots read them.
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

variable "vsphere_allow_unverified_ssl" {
  description = "As the project roots have it for hand runs: true unless tf-config/terraform.tfvars says otherwise."
  type        = bool
  default     = true
}

# From tf-config/shared.tfvars: who may SSH in to move-created.
variable "admin_user" {
  type    = string
  default = "engineer"
}

variable "admin_ssh_public_keys" {
  type    = list(string)
  default = []
}

# From tf-config/test-moves/spike.tfvars (ignored by git).
variable "image_ovf" {
  description = "source/ only: a local copy of the current image's OVA, which move-created is deployed from."
  type        = string
  default     = null
}

variable "target_port_group" {
  description = "target/ only: the scratch tenant's port group the VMs move onto, made by hand for the spike (step 2)."
  type        = string
  default     = "t_movespike"
}

variable "created_disk_gb" {
  description = "Bigger than the image's 10 GB, as a console request is. Step 6 grows it in target/."
  type        = number
  default     = 20
}

variable "imported_num_cpus" {
  description = "What the host client gives a VM deployed from the image's OVA."
  type        = number
  default     = 2
}

variable "imported_disk_gb" {
  description = "The image's disk, as the host client deploys it."
  type        = number
  default     = 10
}

variable "created_record_id" {
  description = "target/ only: move-created's record as <zone id>/<record id>, read from ../source.tfstate."
  type        = string
  default     = null
}

variable "imported_record_id" {
  description = "target/ only: move-imported's record as <zone id>/<record id>, read from ../source.tfstate."
  type        = string
  default     = null
}

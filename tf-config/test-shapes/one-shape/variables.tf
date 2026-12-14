# The same in today/, one-shape/, moved/ and forget/, so one spike.tfvars serves all four and a later plan never quietly
# drops a value (docs/runbooks/vm-one-shape-spike.md). A root ignores the values it doesn't use.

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

# From tf-config/shared.tfvars: who may SSH in to shape-created.
variable "admin_user" {
  type    = string
  default = "engineer"
}

variable "admin_ssh_public_keys" {
  type    = list(string)
  default = []
}

# From tf-config/test-shapes/spike.tfvars (ignored by git).
variable "image_ovf" {
  description = "A local copy of the current image's OVA, which shape-created is deployed from."
  type        = string
}

variable "created_num_cpus" {
  type    = number
  default = 1
}

variable "created_memory" {
  type    = number
  default = 2048
}

variable "created_disk_gb" {
  description = "Bigger than the image's 10 GB, as a console request is. Step 3 grows it."
  type        = number
  default     = 20
}

variable "imported_num_cpus" {
  description = "What the host client gives a VM deployed from the image's OVA."
  type        = number
  default     = 2
}

variable "imported_memory" {
  type    = number
  default = 2048
}

variable "imported_disk_gb" {
  description = "The image's disk, as the host client deploys it. Step 3 grows it."
  type        = number
  default     = 10
}

variable "created_disk_label" {
  description = "one-shape/ only. Step 5 tries \"Hard disk 1\"."
  type        = string
  default     = "disk0"
}

variable "imported_disk_label" {
  description = "one-shape/ only. Step 5 tries \"disk0\"."
  type        = string
  default     = "Hard disk 1"
}

variable "created_keeps_ovf_path" {
  description = "one-shape/ only. Step 6 sets it false, to drop ovf_path from shape-created's call."
  type        = bool
  default     = true
}

variable "moved_disk_label" {
  description = "moved/ only (step 7): the label shape-created is imported with."
  type        = string
  default     = "disk0"
}

variable "created_record_id" {
  description = "moved/ only (step 7): shape-created's record as <zone id>/<record id>, read from ../shapes.tfstate."
  type        = string
  default     = null
}

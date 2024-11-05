variable "vsphere_server" {
  type = string
  sensitive = true
}

variable "vsphere_user" {
  type = string
  sensitive = true
}

variable "vsphere_password" {
  type = string
  sensitive = true
}

variable "local_ovf_path" {
  type = string
}

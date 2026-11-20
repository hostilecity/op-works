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

variable "cloudflare_api_token" {
  type = string
  sensitive = true
}

variable "cloudflare_zone_id" {
  type = string
}

variable "local_ovf_path" {
  type = string
}

variable "cloudflare_getshadetree_zone_id" {
  type = string
}

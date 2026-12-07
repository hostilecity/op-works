# Credential-bound: only the worker (or bin/tf, by hand) sets these; a committed value fails the console's runs.

variable "opnsense_url" {
  description = "OPNsense's address, https://, from the OPNsense integration."
  type        = string
  sensitive   = true
}

variable "opnsense_api_key" {
  type      = string
  sensitive = true
}

variable "opnsense_api_secret" {
  type      = string
  sensitive = true
}

# Which OPNsense interface each network's subnet is on (lan, opt1, ...), and WAN's: in networks.auto.tfvars, which the
# owner keeps (docs/runbooks/console-setup.md). The access files use them for every rule.

variable "network_interfaces" {
  description = "OPNsense's interface for each network: public, protected and private."
  type        = map(string)
  default     = {}
}

variable "wan_interface" {
  description = "OPNsense's WAN interface, where internet grants come in."
  type        = string
  default     = "wan"
}

# shared.tfvars sets these for every project; this one doesn't use them, and declares them so Terraform doesn't warn.

variable "cloudflare_zone_id" {
  type    = string
  default = null
}

variable "admin_ssh_public_keys" {
  type    = list(string)
  default = []
}

variable "fleet_agent_version" {
  type    = string
  default = null
}

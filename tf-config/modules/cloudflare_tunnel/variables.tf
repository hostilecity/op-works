variable "account_id" {
  description = "The Cloudflare account the tunnel is in: its ID, which the console's Cloudflare check records from the zones the token reaches."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{32}$", var.account_id))
    error_message = "account_id is a Cloudflare account ID: 32 lowercase hexadecimal characters."
  }
}

variable "name" {
  description = "The tunnel's name in Cloudflare."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,62}$", var.name))
    error_message = "name is a lowercase name of letters, digits and hyphens, starting with a letter."
  }
}

variable "dns_zone" {
  description = "The Cloudflare zone of the routes' records, by name (as hostilecity.net)."
  type        = string
}

variable "routes" {
  description = "The routes' hostnames, each in dns_zone. Only the Cloudflare side: where each one goes is cloudflared's configuration."
  type        = set(string)
  default     = []

  validation {
    condition     = alltrue([for hostname in var.routes : can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}$", hostname)) && endswith(hostname, ".${var.dns_zone}")])
    error_message = "Each route is a lowercase hostname in dns_zone, such as shadetree.hostilecity.net: no wildcard, and not the zone's apex."
  }
}

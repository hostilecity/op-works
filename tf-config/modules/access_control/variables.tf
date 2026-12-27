variable "account_id" {
  description = "The Cloudflare account the Access applications and policies are in (cloudflare_account_id in tf-config/shared.tfvars)."
  type        = string
  validation {
    condition     = can(regex("^[0-9a-f]{32}$", var.account_id))
    error_message = "Set cloudflare_account_id in tf-config/shared.tfvars: the 32-character ID of the Cloudflare account."
  }
}

variable "otp_idp_id" {
  description = "The account's One-time PIN identity provider's ID, which the console's worker looks up before each plan (ADR 0025 point 4)."
  type        = string
  validation {
    condition     = length(var.otp_idp_id) > 0
    error_message = "The One-time PIN login method's ID is passed by the console's worker: add One-time PIN under Zero Trust, Integrations, Identity providers first."
  }
}

variable "allow_lists" {
  description = "Each allow list's email addresses, by list name. Passed by the console's worker at plan and apply, never in git (ADR 0025 point 2)."
  type        = map(list(string))
  sensitive   = true
}

variable "hostnames" {
  description = "The instance's protected hostnames: each one's allow list, session (30m, 6h, 24h, 168h or 720h) and bypass paths."
  type = list(object({
    hostname = string
    allow    = string
    session  = string
    bypass   = list(string)
  }))
  validation {
    condition     = length(distinct([for h in var.hostnames : h.hostname])) == length(var.hostnames)
    error_message = "A hostname is listed twice."
  }
  validation {
    condition     = alltrue([for h in var.hostnames : can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", h.hostname))])
    error_message = "A hostname isn't a lowercase DNS name."
  }
  validation {
    condition     = alltrue([for h in var.hostnames : contains(["30m", "6h", "24h", "168h", "720h"], h.session)])
    error_message = "A session is one of 30m, 6h, 24h, 168h or 720h."
  }
  # A bypass path starts with / and is never the whole site (/, /*, * or any path made only of / and *): to open the
  # whole site, remove protection.
  validation {
    condition     = alltrue(flatten([for h in var.hostnames : [for p in h.bypass : startswith(p, "/") && !can(regex("^[/*]+$", p))]]))
    error_message = "A bypass path must start with / and can't be made only of / and *: that would open the whole site."
  }
  validation {
    condition     = alltrue([for h in var.hostnames : length(distinct(h.bypass)) == length(h.bypass)])
    error_message = "A hostname has the same bypass path twice."
  }
}

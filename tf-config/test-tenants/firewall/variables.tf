variable "opnsense_url" {
  description = "OPNsense's address, e.g. https://10.27.0.1 over the VPN."
  type        = string
}

variable "opnsense_api_key" {
  description = "The spike's own key (runbook step 1): set as TF_VAR_opnsense_api_key, never in a file in the repo."
  type        = string
  sensitive   = true
}

variable "opnsense_api_secret" {
  type      = string
  sensitive = true
}

variable "allow_insecure" {
  description = "Only if this machine doesn't trust OPNsense's certificate; prefer adding its CA."
  type        = bool
  default     = false
}

variable "parent_interface" {
  description = "The device the uplink lands on: igb1, Protected Network's NIC (owner, 2026-12-11)."
  type        = string
  default     = "igb1"
}

variable "protected_interface" {
  description = "OPNsense's identifier for Protected Network's interface (lan, optN), for the SSH rule from the platform tenant."
  type        = string
}

variable "assigned" {
  description = "Each assigned scratch tenant's interface identifier (optN), from step 5. Empty for stage one."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for name, ifname in var.assigned : contains(["t_scratch1", "t_scratch2"], name) && can(regex("^opt[0-9]+$", ifname))])
    error_message = "Keys are t_scratch1 and t_scratch2, values optN."
  }
}

variable "grant_b_to_a" {
  description = "Step 8: add the pass rule from t_scratch2 to var.grant_target on 22."
  type        = bool
  default     = false
}

variable "grant_target" {
  description = "t_scratch1's first VM's address, from the vms root's output."
  type        = string
  default     = "10.27.192.2"
}

# A tenant's access file as the console generates it (Generated::TenantAccessFile, ACCESS-PORTS), with a migration's
# moved blocks, in a root of its own so Infra CI checks it with terraform fmt and validate. A console spec keeps
# access_tenant_shadetree.tf equal to the generator's output. Never planned or applied: no backend, no provider settings.
terraform {
  required_providers {
    opnsense = {
      source  = "browningluke/opnsense"
      version = "= 0.26.0"
    }
  }
}

variable "network_interfaces" {
  description = "As the network project's."
  type        = map(string)
  default     = { public = "opt1", protected = "lan", private = "opt2" }
}

variable "wan_interface" {
  description = "As the network project's."
  type        = string
  default     = "wan"
}

# As the network project's local.tenant_access (tenants.tf).
locals {
  tenant_access = {
    shadetree = { interface = "opt10", alias = "opw_shadetree", posture = "public" }
    fleet     = { interface = "opt9", alias = "opw_fleet", posture = "protected" }
  }
}

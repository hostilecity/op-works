# The network project's own tenants.tf and variables.tf (links), without its access files and its state, so that Infra CI's
# terraform test plans them with tenants files of its own (TENANT-RAILS, ADR 0026). Never planned or applied for real.
terraform {
  required_providers {
    opnsense = {
      source  = "browningluke/opnsense"
      version = "= 0.26.0"
    }
  }
}

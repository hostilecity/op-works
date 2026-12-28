# The host root's own main.tf and variables.tf (links), without its state, so that Infra CI's terraform test plans them with
# tenants files of its own (TENANT-RAILS, ADR 0026). Never planned or applied for real.
terraform {
  required_providers {
    vsphere = {
      source  = "hashicorp/vsphere"
      version = "~> 2.12"
    }
  }
}

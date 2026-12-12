# The ESXi host's own networking for tenants (ACCESS-SEGMENTS, ADR 0021 section 6): one port group per tenant, from
# the generated tenants file. Its own root and state, and the only one run with the op-works-net account, which holds
# Host.Config.Network alone. VM projects never touch networking (their account's check refuses Host.Config.*).
terraform {
  backend "gcs" {
    bucket = "tf-state-hostilecity"
    prefix = "projects/host"
  }

  required_providers {
    vsphere = {
      source  = "hashicorp/vsphere"
      version = "~> 2.12"
    }
  }
}

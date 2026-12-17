# The console's OPNsense rules and aliases (ADR 0016, FR-6.1): one root and state of its own (ADR 0010), as OPNsense is
# one firewall for every project. The console writes access_<name>.tf files (a legacy VM's) and access_tenant_<name>.tf files
# (a tenant's rules, ACCESS-PORTS) here through change requests; nothing else.
terraform {
  backend "gcs" {
    bucket = "tf-state-hostilecity"
    prefix = "projects/network"
  }

  required_providers {
    # Filter rules, aliases and port forwards (browningluke/opnsense, pre-1.0, so pinned exactly and upgraded by hand, its
    # hashes in .terraform.lock.hcl). Port forwards use OPNsense's d_nat API, which needs OPNsense 26.1 or later (OQ-8).
    opnsense = {
      source  = "browningluke/opnsense"
      version = "= 0.26.0"
    }
  }
}

# The console's OPNsense rules and aliases (ADR 0016, FR-6.1): one root and state of its own (ADR 0010), as OPNsense is
# one firewall for every project. The console writes access_<name>.tf files here through change requests; nothing else.
terraform {
  backend "gcs" {
    bucket = "tf-state-hostilecity"
    prefix = "projects/network"
  }

  required_providers {
    # Filter rules and aliases (browningluke/opnsense, pre-1.0, so pinned exactly and upgraded by hand). Port forwards for
    # internet grants need destination NAT, which this provider lacks: decided with ACCESS-POLICIES (OQ-8).
    opnsense = {
      source  = "browningluke/opnsense"
      version = "= 0.26.0"
    }
  }
}

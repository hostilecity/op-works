# The spike's optional firewall part: two aliases and one rule of its own, linked by fw-before/ and fw-after/, with a
# local state of their own. The rule is off (enabled = false) and names only these aliases, so it never passes traffic.

terraform {
  required_version = "~> 1.17.0"

  backend "local" {
    path = "../out/firewall.tfstate"
  }

  required_providers {
    opnsense = {
      source  = "browningluke/opnsense"
      version = "0.26.0"
    }
  }
}

provider "opnsense" {
  uri            = var.opnsense_url
  api_key        = var.opnsense_api_key
  api_secret     = var.opnsense_api_secret
  allow_insecure = false
}

variable "opnsense_url" {
  type      = string
  sensitive = true
}

variable "opnsense_api_key" {
  type      = string
  sensitive = true
}

variable "opnsense_api_secret" {
  type      = string
  sensitive = true
}

variable "dns_zone" {
  type    = string
  default = null
}

resource "opnsense_firewall_alias" "hosts" {
  for_each = local.hosts

  name        = each.value.alias
  type        = "host"
  content     = [each.value.host]
  description = "spike ${each.key}, safe to delete"
}

resource "opnsense_firewall_alias" "ports" {
  for_each = local.ports

  name        = each.value.alias
  type        = "port"
  content     = ["443"]
  description = "spike ${each.key}, safe to delete"
}

resource "opnsense_firewall_filter" "targets" {
  for_each = { t000001 = local.name }

  enabled     = false
  description = "spike rule to ${each.value}, off, safe to delete"
  sequence    = 9999
  interface   = { interface = ["lan"] }
  filter = {
    quick     = true
    action    = "pass"
    direction = "in"
    protocol  = "TCP"
    source    = { net = opnsense_firewall_alias.hosts[each.value].name }
    destination = {
      net  = opnsense_firewall_alias.hosts[each.value].name
      port = opnsense_firewall_alias.ports["${each.value}/https"].name
    }
  }
}

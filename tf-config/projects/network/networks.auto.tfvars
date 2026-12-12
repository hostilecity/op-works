# OPNsense's interface for each network's subnet (Interfaces, Assignments: the identifier, such as lan or opt1), and
# WAN's. The owner sets these once (docs/runbooks/console-setup.md); a grant or exposure on a network that isn't here
# fails the network project's plan with a message saying so.
network_interfaces = {
  # public    = "opt1"
  # protected = "lan"
  # private   = "opt2"
}

wan_interface = "wan"

# What every tenant may reach besides DNS to OPNsense, time and HTTP/HTTPS to the internet (modules/tenant): by name,
# a net (an address, CIDR or OPNsense alias), port and protocol. For example the fleet agent's API on the fleet VM.
tenant_baseline = {
  # fleet_agent = { net = "<fleet-cmdb agent API address>", port = "443", protocol = "TCP" }
}

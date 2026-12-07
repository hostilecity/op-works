# OPNsense's interface for each network's subnet (Interfaces, Assignments: the identifier, such as lan or opt1), and
# WAN's. The owner sets these once (docs/runbooks/console-setup.md); a grant or exposure on a network that isn't here
# fails the network project's plan with a message saying so.
network_interfaces = {
  # public    = "opt1"
  # protected = "lan"
  # private   = "opt2"
}

wan_interface = "wan"

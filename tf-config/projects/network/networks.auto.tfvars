# OPNsense's interface for each network's subnet (Interfaces, Assignments: the identifier, such as lan or opt1), and
# WAN's. The owner sets these once (docs/runbooks/console-setup.md); a grant or exposure on a network that isn't here
# fails the network project's plan with a message saying so.
network_interfaces = {
  public    = "opt1"
  protected = "lan"
  private   = "opt2"
}

wan_interface = "wan"

# What every tenant may reach besides DNS to OPNsense and time, whatever its posture (modules/tenant; only a public
# tenant also has HTTP/HTTPS to the internet, ADR 0024): by name, a net (an address, CIDR or OPNsense alias), port and
# protocol. For example the fleet agent's API on the fleet VM.
tenant_baseline = {
  # fleet_agent = { net = "<fleet-cmdb agent API address>", port = "443", protocol = "TCP" }
}

# Where SSH into every tenant comes from (modules/tenant): the network the console's worker and the runner are on, and
# its OPNsense interface. The legacy protected /24 today; add (then drop this one for) their tenants once they move.
tenant_management = {
  legacy_protected = { interface = "lan", net = "10.27.0.0/24" }
  op-works         = { interface = "opt9", net = "10.27.192.16/28" }  # the console's tenant (CONSOLE-MOVE-RUNBOOK)
  runners          = { interface = "opt11", net = "10.28.192.64/28" } # deploys reach every tenant over SSH (#50)
}

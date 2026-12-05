# Re-import of this project's existing VMs without the laptop's OVF path (#102). Each VM leaves Terraform's state at
# its old address, untouched in vSphere (destroy = false), and is imported at modules/vm/imported's address in the
# same apply. A standalone host's only datacenter is ha-datacenter (review R103-3). Apply it from the laptop before
# the pull request merges, after a state backup and a VM snapshot: the plan must show only imports and "will no
# longer be managed", with no disk change. Once applied everywhere, a later pull request deletes this file.

removed {
  from = module.fleet.vsphere_virtual_machine.this

  lifecycle {
    destroy = false
  }
}

import {
  to = module.fleet.vsphere_virtual_machine.vm
  id = "/ha-datacenter/vm/fleet"
}

removed {
  from = module.sandbox.vsphere_virtual_machine.this

  lifecycle {
    destroy = false
  }
}

import {
  to = module.sandbox.vsphere_virtual_machine.vm
  id = "/ha-datacenter/vm/sandbox"
}

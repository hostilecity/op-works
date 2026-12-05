# Re-import of this project's existing VMs without the laptop's OVF path (#102). Each VM leaves Terraform's state at
# its old address, untouched in vSphere (destroy = false), and is imported at modules/vm/imported's address in the
# same apply. The plan must show only imports and "will no longer be managed": stop if it would add, change or
# destroy anything. Once applied, a later pull request deletes this file.

removed {
  from = module.lb.vsphere_virtual_machine.this

  lifecycle {
    destroy = false
  }
}

import {
  to = module.lb.vsphere_virtual_machine.vm
  id = "/dc-01/vm/lb"
}

removed {
  from = module.console.vsphere_virtual_machine.this

  lifecycle {
    destroy = false
  }
}

import {
  to = module.console.vsphere_virtual_machine.vm
  id = "/dc-01/vm/console"
}

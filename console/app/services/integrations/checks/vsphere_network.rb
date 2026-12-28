module Integrations
  module Checks
    # The ESXi account for tenants' port groups (ACCESS-SEGMENTS, ADR 0021 section 6): the owner's op-works-net, whose
    # role holds Host.Config.Network alone. Checked like the VM account (Vsphere), but the other way round: it must hold
    # the network privilege, and nothing that manages VMs, other host configuration or permissions (NFR-1).
    class VsphereNetwork < Vsphere
      NEEDED = %w[Host.Config.Network].freeze
      VOLUMES = {}.freeze # volumes are the VM account's
      REMOVE_DISK = nil
      # An allowlist, the other way round from the VM account's: anything but the network privilege and the read-only
      # System ones is more than it needs, so a privilege no list here names still fails.
      FORBIDDEN = /\A(?!Host\.Config\.Network\z|System\.(?:Anonymous|Read|View)\z)/
      KNOWN_FORBIDDEN = %w[Authorization.ModifyPermissions Authorization.ModifyRoles Host.Config.Settings Host.Config.Storage Host.Config.NetService
                           Host.Local.CreateVM Host.Local.ManageUserGroups VirtualMachine.Inventory.Create
                           VirtualMachine.Inventory.Delete Datastore.AllocateSpace Resource.AssignVMToPool Global.Settings Global.Licenses
                           Sessions.TerminateSession].freeze
      HOLDS = "Holds Host.Config.Network, which tenants' port groups need".freeze
      LIMITED = "Can't manage instances, change other host configuration or change permissions".freeze
    end
  end
end

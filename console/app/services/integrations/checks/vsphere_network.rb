module Integrations
  module Checks
    # The ESXi account for tenants' port groups (ACCESS-SEGMENTS, ADR 0021 section 6): the owner's op-works-net, whose
    # role holds Host.Config.Network alone. Checked like the VM account (Vsphere), but the other way round: it must hold
    # the network privilege, and nothing that manages VMs, other host configuration or permissions (NFR-1).
    class VsphereNetwork < Vsphere
      NEEDED = %w[Host.Config.Network].freeze
      FORBIDDEN = /\A(?:Host\.Config\.(?!Network\z)|Authorization\.|VirtualMachine\.|Datastore\.(?!Browse\z)|Resource\.|Global\.Settings\z|Global\.Licenses\z|Sessions\.TerminateSession\z)/
      KNOWN_FORBIDDEN = %w[Authorization.ModifyPermissions Authorization.ModifyRoles Host.Config.Settings Host.Config.Storage VirtualMachine.Inventory.Create
                           VirtualMachine.Inventory.Delete Datastore.AllocateSpace Resource.AssignVMToPool Global.Settings Global.Licenses
                           Sessions.TerminateSession].freeze
      HOLDS = "Holds Host.Config.Network, which tenants' port groups need".freeze
      LIMITED = "Can't manage VMs, change other host configuration or change permissions".freeze
    end
  end
end

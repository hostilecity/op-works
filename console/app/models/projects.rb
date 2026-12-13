# The Terraform roots the console runs (ADR 0010): the VM projects in config/console.yml, and the network project, which
# holds the console's OPNsense rules (ADR 0016) and no VMs.
module Projects
  NETWORK = "network".freeze
  # The host root (ACCESS-SEGMENTS, ADR 0021 section 6): tenants' port groups, run with its own ESXi account
  # (the ESXi host networking integration), never the VM projects'.
  HOST = "host".freeze

  module_function

  def vm = Rails.configuration.x.console.fetch(:projects)

  def terraform = [ *vm, NETWORK, HOST ].uniq.freeze

  # At boot (config/initializers/projects.rb): network is never a VM project, or a VM run could get OPNsense's
  # credential (review R129-4).
  def check!
    raise ArgumentError, "config/console.yml projects: #{NETWORK} is the network project (ADR 0016), not a VM project" if vm.include?(NETWORK)
    raise ArgumentError, "config/console.yml projects: #{HOST} is the host root (ADR 0021), not a VM project" if vm.include?(HOST)
  end

  def network?(project) = project == NETWORK

  def host?(project) = project == HOST

  # A root with no VMs in it: nothing to record as instances or services after a plan.
  def without_vms?(project) = network?(project) || host?(project)

  # The roots that read the generated tenants file (tf-config/generated/tenants.tfvars): the host root and the network
  # project, which make tenants from it. A legacy VM project no longer declares it (VM-DNS-ZONE, ADR 0023 point 1), so
  # Terraform would warn of an undeclared variable.
  def reads_tenants?(project) = network?(project) || host?(project)
end

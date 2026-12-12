# The Terraform roots the console runs (ADR 0010): the VM projects in config/console.yml, and the network project, which
# holds the console's OPNsense rules (ADR 0016) and no VMs.
module Projects
  NETWORK = "network".freeze

  module_function

  def vm = Rails.configuration.x.console.fetch(:projects)

  def terraform = [ *vm, NETWORK ].uniq.freeze

  # At boot (config/initializers/projects.rb): network is never a VM project, or a VM run could get OPNsense's
  # credential (review R129-4).
  def check!
    raise ArgumentError, "config/console.yml projects: #{NETWORK} is the network project (ADR 0016), not a VM project" if vm.include?(NETWORK)
  end

  def network?(project) = project == NETWORK

  # The host root (ACCESS-SEGMENTS, ADR 0021 section 6): tenants' port groups, run with its own ESXi account.
  HOST = "host".freeze

  # The roots that read the generated tenants file (tf-config/generated/tenants.tfvars).
  def reads_tenants?(project) = [ NETWORK, HOST ].include?(project)
end

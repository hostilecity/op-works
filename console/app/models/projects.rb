# The Terraform roots the console runs (ADR 0010): the VM projects in config/console.yml, and the network project, which
# holds the console's OPNsense rules (ADR 0016) and no VMs.
module Projects
  NETWORK = "network".freeze

  module_function

  def vm = Rails.configuration.x.console.fetch(:projects)

  def terraform = [ *vm, NETWORK ]

  def network?(project) = project == NETWORK
end

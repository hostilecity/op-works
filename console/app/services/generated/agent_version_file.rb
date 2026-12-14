module Generated
  # The fleet agent version file (FR-1.5, ADR 0013): tf-config/generated/fleet_agent.tfvars, holding only
  # fleet_agent_version. VMs created from then on install that release at first boot, and image builds record it. The
  # worker and tf-config/bin/tf read it after shared.tfvars. One of the two generated files outside a tenant's root, with the tenants file.
  class AgentVersionFile
    PATH = "tf-config/generated/fleet_agent.tfvars".freeze
    # A bare release, as fleet-cmdb imports it and the enroll script expects: no leading v (modules/cloud-init).
    VERSION = /\A\d{1,4}\.\d{1,4}\.\d{1,4}\z/
    # The line Terraform reads, and image builds too.
    LINE = /^\s*fleet_agent_version\s*=\s*"(\d{1,4}\.\d{1,4}\.\d{1,4})"/

    attr_reader :version

    def initialize(version:)
      raise ArgumentError, "version must be a bare release such as 0.2.0" unless VERSION.match?(version.to_s)

      @version = version
    end

    def self.read(text) = text.to_s[LINE, 1]

    def path = PATH

    # Nothing a Terraform file declares: it holds a variable's value, not a declaration.
    def declarations = []

    def content = Header.wrap(body)

    def body
      <<~HCL
        # The fleet agent release that VMs created from now on install at first boot, and that image builds record (FR-1.5).
        # Agents already running update through fleet-cmdb's rollouts, not this. Change it in Settings, Fleet agent.
        fleet_agent_version = "#{version}"
      HCL
    end
  end
end

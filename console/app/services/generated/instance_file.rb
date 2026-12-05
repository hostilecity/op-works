module Generated
  # One instance's Terraform file (ADR 0004): a call to modules/vm and the instance's address as an output, in the shape
  # the six hand-written files already have. Rendered from an instance's values; terraform fmt leaves it unchanged.
  class InstanceFile
    # A DNS label and an HCL identifier, as modules/vm validates its name: at least two characters, no hyphen at the end
    # (review R87-2).
    NAME = /\A[a-z][a-z0-9-]{0,61}[a-z0-9]\z/
    # Declared by every project's providers.tf.
    RESERVED = %w[placement].freeze
    NETWORKS = %w[public protected].freeze
    GUEST_ID = /\A[A-Za-z0-9_]{1,64}\z/

    attr_reader :project, :name

    # num_cpus, memory_mb and disk_gb: the size. network: which of the project's port groups (modules/placement).
    # guest_id: as vSphere knows the OS. dns_name: the record's name when it isn't <name>-vm. fleet_agent: FR-1.3.
    def initialize(project:, name:, num_cpus:, memory_mb:, disk_gb:, guest_id:, network: "public", dns_name: nil, fleet_agent: false)
      raise ArgumentError, "unknown project #{project.inspect}" unless Rails.configuration.x.console.fetch(:projects).include?(project)
      raise ArgumentError, "name must be a lowercase DNS label" unless NAME.match?(name.to_s)
      raise ArgumentError, "#{name} is reserved" if RESERVED.include?(name)
      raise ArgumentError, "unknown network #{network.inspect}" unless NETWORKS.include?(network)
      raise ArgumentError, "guest_id must be a vSphere guest ID" unless GUEST_ID.match?(guest_id.to_s)
      raise ArgumentError, "dns_name must be a lowercase DNS label" unless dns_name.nil? || NAME.match?(dns_name)
      raise ArgumentError, "fleet_agent must be true or false" unless [ true, false ].include?(fleet_agent)

      @project = project
      @name = name
      @arguments = {
        "name" => quoted(name),
        "placement" => "module.placement.placement",
        "network_id" => "module.placement.network_ids.#{network}",
        "num_cpus" => whole(num_cpus, 1..256),
        "memory" => whole(memory_mb, 256..4_194_304),
        "disk_gb" => whole(disk_gb, 1..65_536),
        "guest_id" => quoted(guest_id),
        "ovf_path" => "var.local_ovf_path",
        "zone_id" => "var.cloudflare_zone_id",
        "dns_name" => dns_name && quoted(dns_name),
        "fleet_agent" => fleet_agent.to_s
      }.compact
    end

    def path = Writer.path_for(project, name)

    def output_name = "#{name}-ipv4"

    def content = Header.wrap(body)

    def body
      width = @arguments.keys.map(&:length).max
      lines = @arguments.map { |key, value| "  #{key.ljust(width)} = #{value}" }
      <<~HCL
        module "#{name}" {
          source = "../../modules/vm"

        #{lines.join("\n")}
        }

        output "#{output_name}" {
          value = module.#{name}.ipv4
        }
      HCL
    end

    private

    # Every value is validated above, so quoting needs no escapes; to_json is HCL's string syntax for these.
    def quoted(value) = value.to_json

    def whole(value, range)
      raise ArgumentError, "#{value.inspect} is not a whole number in #{range}" unless value.is_a?(Integer) && range.cover?(value)

      value.to_s
    end
  end
end

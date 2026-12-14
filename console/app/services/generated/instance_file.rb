module Generated
  # One instance's Terraform file (ADR 0004): a call to modules/vm and the instance's address as an output, in the shape
  # the six hand-written files already have. Rendered from an instance's values; terraform fmt leaves it unchanged.
  # Since VM-ONE-SHAPE (ADR 0023 point 9) every file calls the one modules/vm, created, imported or moved alike.
  class InstanceFile
    # A DNS label and an HCL identifier, as modules/vm validates its name: at least two characters, no hyphen at the end
    # (review R87-2).
    NAME = /\A[a-z][a-z0-9-]{0,61}[a-z0-9]\z/
    # Declared by every tenant root's providers.tf.
    RESERVED = %w[placement].freeze
    # The port groups modules/placement looks up, as its network_ids output's keys (a spec keeps them equal). A file is
    # rendered for any of them, so changing console.yml's list never breaks a change already made (R124-2).
    PLACEMENT_NETWORKS = %w[public protected private].freeze
    # A VM on a tenant's port group (ACCESS-SEGMENTS, ADR 0021): modules/placement's tenant_network_id. Every VM requested
    # now goes there; the legacy networks stay for VMs made before.
    TENANT = "tenant".freeze
    # Without console.yml's networks (#50), the two the console has always offered.
    DEFAULT_NETWORKS = { "public" => "Public", "protected" => "Protected" }.freeze
    GUEST_ID = /\A[A-Za-z0-9_]{1,64}\z/
    # An OVA on the worker's volume (P2-REQUEST): an absolute path, no "..", nothing to escape.
    IMAGE = %r{\A/(?!.*\.\./)[A-Za-z0-9._/-]{1,250}\.ova\z}
    # The disk's label as the VM's state holds it, which modules/vm validates: a VM created from an image has "disk0", and
    # an imported or moved one vSphere's own "Hard disk 1" (VM-ONE-SHAPE spike, #239). The provider matches disks by
    # label, so it is read from state, never guessed.
    DISK_LABELS = [ "disk0", "Hard disk 1" ].freeze
    # A VM the console requests is created from an image, and its disk labelled so.
    CREATED_DISK_LABEL = "disk0".freeze

    attr_reader :tenant, :name

    # tenant: the key of the tenant whose root holds the file. num_cpus, memory_mb and disk_gb: the size. network: which
    # of the root's port groups (modules/placement): its tenant's, or a legacy one.
    # guest_id: as vSphere knows the OS. dns_zone: the Cloudflare zone of its record, by name, which modules/vm looks up
    # (VM-DNS-ZONE, ADR 0023 point 6); nil only to read a change recorded before it again (its file had
    # zone_id = var.cloudflare_zone_id), and such a file is never written (writable?, Writer). dns_name: the record's name
    # when it isn't <name>-vm. fleet_agent: FR-1.3.
    # image_ovf: for a VM the console requests (P2-REQUEST), the image it is created from, kept as a literal so a later
    # default image changes no existing VM; it boots through cloud-init, which enrolls the fleet agent from a one-time
    # token in its own sensitive variable when fleet_agent is set. Without it, no source: an imported or moved VM (#102).
    # disk_label: one of DISK_LABELS, required for every file written; nil only to read a change recorded before
    # VM-ONE-SHAPE again, which renders the form of then (modules/vm/imported for a VM without image_ovf, no disk_label)
    # and is never written (writable?).
    def initialize(tenant:, name:, num_cpus:, memory_mb:, disk_gb:, guest_id:, dns_zone: nil, network: "public", dns_name: nil, fleet_agent: false, image_ovf: nil,
                   disk_label: nil)
      raise ArgumentError, "unknown tenant #{tenant.to_s.first(64).inspect}" unless Tenants::Roots.vm.include?(tenant)
      raise ArgumentError, "name must be a lowercase DNS label" unless NAME.match?(name.to_s)
      raise ArgumentError, "#{name} is reserved" if RESERVED.include?(name)
      raise ArgumentError, "unknown network #{network.inspect}" unless [ *PLACEMENT_NETWORKS, TENANT ].include?(network)
      raise ArgumentError, "guest_id must be a vSphere guest ID" unless GUEST_ID.match?(guest_id.to_s)
      raise ArgumentError, "dns_zone must be a DNS zone name, as hostilecity.net" unless dns_zone.nil? || Integrations::Catalog::DOMAIN.match?(dns_zone)
      raise ArgumentError, "dns_name must be a lowercase DNS label" unless dns_name.nil? || NAME.match?(dns_name)
      raise ArgumentError, "fleet_agent must be true or false" unless [ true, false ].include?(fleet_agent)
      raise ArgumentError, "image_ovf must be an absolute path to an .ova" unless image_ovf.nil? || IMAGE.match?(image_ovf)
      raise ArgumentError, "disk_label must be #{DISK_LABELS.map(&:inspect).join(' or ')}" unless disk_label.nil? || DISK_LABELS.include?(disk_label)

      @tenant = tenant
      @name = name
      @dns_zone = dns_zone
      @image_ovf = image_ovf
      @fleet_agent = fleet_agent
      @disk_label = disk_label
      @arguments = {
        "name" => quoted(name),
        "placement" => "module.placement.placement",
        "network_id" => network == TENANT ? "module.placement.tenant_network_id" : "module.placement.network_ids.#{network}",
        "num_cpus" => whole(num_cpus, 1..256),
        "memory" => whole(memory_mb, 256..4_194_304),
        "disk_gb" => whole(disk_gb, 1..65_536),
        "disk_label" => disk_label && quoted(disk_label),
        "guest_id" => quoted(guest_id),
        "ovf_path" => image_ovf && quoted(image_ovf),
        **(dns_zone ? { "dns_zone" => quoted(dns_zone) } : { "zone_id" => "var.cloudflare_zone_id" }),
        "dns_name" => dns_name && quoted(dns_name),
        "guestinfo" => image_ovf && "module.#{cloud_init_name}.guestinfo",
        "fleet_agent" => fleet_agent.to_s
      }.compact
    end

    # The networks a request may choose, key => label: console.yml's networks, each one placement has (R124-1), else
    # public and protected. Checked at boot too (config/initializers/console_networks.rb).
    def self.networks
      configured = Rails.configuration.x.console[:networks].presence
      return DEFAULT_NETWORKS unless configured

      configured.to_h { |key, label| [ key.to_s, label.to_s ] }.tap do |networks|
        unknown = networks.keys - PLACEMENT_NETWORKS
        raise ArgumentError, "console.yml networks: #{unknown.join(', ')} isn't a network modules/placement has" if unknown.any?
      end
    end

    def path = Writer.path_for(tenant, name)

    def output_name = "#{name}-ipv4"

    def requested? = !@image_ovf.nil?

    # Whether it may be written: a file without its zone is the form from before VM-DNS-ZONE, and one without its disk
    # label the form from before VM-ONE-SHAPE, kept only to read old changes again (their pages, update!, the token
    # variable). Roots no longer declare var.cloudflare_zone_id, and modules/vm/imported is gone.
    def writable? = !@dns_zone.nil? && !@disk_label.nil?

    # Which form it misses, for the Writer's refusal: :no_zone or :no_disk_label, or nil when writable.
    def unwritable_reason
      return :no_zone if @dns_zone.nil?

      :no_disk_label if @disk_label.nil?
    end

    def cloud_init_name = "#{name}_cloud_init"

    # The variable that carries the agent's one-time token, given only to the runs that plan and apply this change, as
    # TF_VAR_<it>. Hyphens become underscores: names have no underscores, so no two instances share one.
    def token_variable = (requested? && @fleet_agent) ? "fleet_token_#{name.tr('-', '_')}" : nil

    # What this file declares, which no other file of its root may (Writer).
    def declarations
      [ [ "module", name ], [ "output", output_name ] ] +
        (requested? ? [ [ "module", cloud_init_name ] ] : []) + (token_variable ? [ [ "variable", token_variable ] ] : [])
    end

    def content = Header.wrap(body)

    def body
      [ (token_block if token_variable), (cloud_init_block if requested?), <<~HCL ].compact.join("\n")
        module "#{name}" {
          source = "../../modules/#{requested? || @disk_label ? 'vm' : 'vm/imported'}"

        #{aligned(@arguments)}
        }

        output "#{output_name}" {
          value = module.#{name}.ipv4
        }
      HCL
    end

    private

    def token_block
      <<~HCL
        variable "#{token_variable}" {
          description = "One-time fleet-cmdb pre-registration token for #{name}'s agent, given by the console only to the runs that create it."
          type        = string
          default     = null
          sensitive   = true
        }
      HCL
    end

    def cloud_init_block
      arguments = {
        "hostname" => quoted(name), "admin_user" => "var.admin_user", "ssh_keys" => "var.admin_ssh_public_keys",
        "fleet_agent_version" => "var.fleet_agent_version", "fleet_server_url" => "var.fleet_server_url",
        "fleet_token" => token_variable ? "var.#{token_variable}" : "null"
      }
      <<~HCL
        module "#{cloud_init_name}" {
          source = "../../modules/cloud-init"

        #{aligned(arguments)}
        }
      HCL
    end

    def aligned(arguments)
      width = arguments.keys.map(&:length).max
      arguments.map { |key, value| "  #{key.ljust(width)} = #{value}" }.join("\n")
    end

    # Every value is validated above, so quoting needs no escapes; to_json is HCL's string syntax for these.
    def quoted(value) = value.to_json

    def whole(value, range)
      raise ArgumentError, "#{value.inspect} is not a whole number in #{range}" unless value.is_a?(Integer) && range.cover?(value)

      value.to_s
    end
  end
end

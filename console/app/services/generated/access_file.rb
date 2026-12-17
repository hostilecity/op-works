module Generated
  # One instance's access policies (ACCESS-POLICIES, ACCESS-EGRESS, ADR 0016): tf-config/projects/network/access_<name>.tf,
  # a call of modules/access with what it exposes, who may reach each exposure, and the OPNsense aliases it may reach
  # outbound, with the generated header (FR-2.4). Written so terraform fmt leaves it as it is.
  #
  # A VM on a tenant's network (ACCESS-SEGMENTS, ADR 0021 section 3) has network "tenant" and "tenant" => that tenant's name:
  # its egress is its tenant's, from the tenant's /28 on the tenant's interface. A grant may come from a tenant
  # ("from" => "tenant", "source" => its name), as a rule on that tenant's interface. Both read
  # the network project's local.tenant_access, passed only to files that use a tenant, so a legacy VM's file is as it was.
  #
  # state: { "network" => ..., "tenant" => a new tenant's name (network tenant only), "host" => DNS name,
  #          "exposures" => { name => { "ports" => ["5432"], "protocol" => "TCP" } },
  #          "grants" => [ { "id" => "g1a2b3c", "exposure" => name, "from" => "instance"|"network"|"internet",
  #                          "source" => instance or network, "source_host" => ..., "source_network" => ..., "wan_port" => 8443,
  #                          "reason" => text } ],
  #          "egress" => [ { "id" => "e1a2b3c", "alias" => name, "ports" => "443", "protocol" => "TCP", "reason" => text } ] }
  class AccessFile
    PATH = %r{\Atf-config/projects/network/access_(?<name>[a-z][a-z0-9-]{0,61}[a-z0-9])\.tf\z}
    NAME = InstanceFile::NAME
    HOST = /\A(?=.{1,253}\z)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+\z/
    EXPOSURE = /\A[a-z][a-z0-9-]{0,30}\z/
    PORT = /\A(?:[1-9]\d{0,4})(?::[1-9]\d{0,4})?\z/ # 5432, or a range 8000:8010
    PROTOCOLS = %w[TCP UDP TCP/UDP].freeze
    FROM = %w[instance network tenant internet].freeze
    TENANT = InstanceFile::TENANT
    ID = /\A[ge][0-9a-f]{6}\z/
    ALIAS = /\A[A-Za-z][A-Za-z0-9_]{0,30}\z/ # an alias the owner made in OPNsense
    # Words a rule's net takes as something else: every address, OPNsense itself, or an interface's net or address (R153-4).
    NOT_ALIASES = /\A(?:any|self|(?:lan|wan|opt\d+|lo\d*)(?:ip)?)\z/i
    REASON = 200

    attr_reader :name, :state

    def self.path_for(name) = "tf-config/projects/network/access_#{name}.tf"

    def self.new_id(kind) = "#{kind}#{SecureRandom.hex(3)}"

    # An OPNsense alias name the console owns: opw_, letters, digits and _, 31 characters at most. Alias names are global
    # in OPNsense and the readable part is lossy (- becomes _), so a hash of the kind and parts always follows it: no two
    # objects share one (review R153-3).
    def self.alias_name(kind, *parts)
      readable = parts.join("_").gsub(/[^A-Za-z0-9_]/, "_")[0, 20]
      "opw_#{readable}_#{Digest::SHA256.hexdigest([ kind, *parts ].join('/'))[0, 6]}"
    end

    # posture: the VM's tenant's, which limits its grants (ADR 0024, amending ADR 0021 section 2); by default its tenant's row's, for a VM in
    # a tenant. modules/access checks the same from the network project's local.tenant_access.
    def initialize(name:, state:, posture: nil)
      raise ArgumentError, "name must be a lowercase DNS label" unless NAME.match?(name.to_s)

      @name = name
      state = state.deep_stringify_keys
      @posture = posture || (state["tenant"].present? ? Tenant.networked.find_by(key: state["tenant"].to_s)&.posture : nil)
      @state = check(state)
    end

    def path = self.class.path_for(name)

    def declarations = [ [ "module", "access_#{name}" ] ]

    # Nothing left to say: the file is deleted instead.
    def empty? = state["exposures"].empty? && state["grants"].empty? && state["egress"].empty?

    def content = Header.wrap(body)

    def body
      exposures = state["exposures"].map do |exposure, spec|
        [ quote(exposure), "{ alias = #{quote(self.class.alias_name("port", name, exposure))}, ports = #{list(spec['ports'])}, protocol = #{quote(spec['protocol'])} }" ]
      end
      grants = state["grants"].map { |grant| object(grant_values(grant)) }
      egress = state["egress"].map { |e| object([ [ "id", quote(e["id"]) ], [ "alias", quote(e["alias"]) ], [ "ports", quote(e["ports"]) ], [ "protocol", quote(e["protocol"]) ] ]) }
      arguments = [ [ "source", quote("../../modules/access") ], [ "name", quote(name) ], [ "host", quote(state["host"]) ],
                    [ "host_alias", quote(self.class.alias_name("host", name)) ], [ "network", quote(state["network"]) ] ]
      arguments << [ "tenant", quote(state["tenant"]) ] if state["tenant"]
      arguments += [ [ "interfaces", "var.network_interfaces" ], [ "wan_interface", "var.wan_interface" ] ]
      arguments << [ "tenants", "local.tenant_access" ] if uses_tenants?
      <<~HCL
        module #{quote("access_#{name}")} {
        #{aligned(arguments, indent: 2)}

          exposures = #{exposures.empty? ? '{}' : "{\n#{aligned(exposures, indent: 4)}\n  }"}

          grants = #{grants.empty? ? '[]' : "[\n#{grants.map { "    #{_1}," }.join("\n")}\n  ]"}

          egress = #{egress.empty? ? '[]' : "[\n#{egress.map { "    #{_1}," }.join("\n")}\n  ]"}
        }
      HCL
    end

    # Whether the file names a tenant: its own VM's, or a grant's source.
    def uses_tenants? = state["tenant"].present? || state["grants"].any? { _1["from"] == "tenant" }

    private

    def grant_values(grant)
      values = [ [ "id", quote(grant["id"]) ], [ "exposure", quote(grant["exposure"]) ], [ "from", quote(grant["from"]) ] ]
      case grant["from"]
      when "instance"
        values + [ [ "source", quote(grant["source"]) ], [ "source_host", quote(grant["source_host"]) ],
                   [ "source_alias", quote(self.class.alias_name("source", name, grant["id"])) ], [ "source_network", quote(grant["source_network"]) ] ]
      when "network", "tenant" then values + [ [ "source", quote(grant["source"]) ] ]
      else values + [ [ "wan_port", grant["wan_port"].to_s ] ]
      end
    end

    def check(state)
      networks = InstanceFile.networks.keys
      raise ArgumentError, "network must be one of #{[ *networks, TENANT ].join(', ')}" unless [ *networks, TENANT ].include?(state["network"])
      if (state["network"] == TENANT) != state["tenant"].present?
        raise ArgumentError, "an instance in a tenant names its tenant, and only such an instance does"
      end
      raise ArgumentError, "tenant must be a new tenant's name" if state["tenant"] && !Tenants::Roots::NAME.match?(state["tenant"].to_s)
      raise ArgumentError, "host must be a DNS name" unless HOST.match?(state["host"].to_s)

      exposures = state.fetch("exposures", {})
      raise ArgumentError, "exposures must be a mapping" unless exposures.is_a?(Hash)

      exposures.each do |exposure, spec|
        raise ArgumentError, "#{exposure.inspect} isn't an exposure name: lowercase letters, digits and -" unless EXPOSURE.match?(exposure)
        ports = Array(spec["ports"])
        raise ArgumentError, "#{exposure} needs ports, such as 5432 or 8000:8010" if ports.empty? || ports.size > 16 || !ports.all? { port?(_1) }
        raise ArgumentError, "#{exposure}'s protocol must be #{PROTOCOLS.join(', ')}" unless PROTOCOLS.include?(spec["protocol"])
      end
      grants = Array(state["grants"])
      grants.each { check_grant(_1, exposures, networks) }
      check_posture(grants) if state["network"] == TENANT
      egress = Array(state["egress"])
      egress.each { check_egress(_1) }
      ids = (grants + egress).map { _1["id"] }
      raise ArgumentError, "an id is used twice" unless ids.uniq.size == ids.size

      { "network" => state["network"], "tenant" => state["tenant"].presence, "host" => state["host"], "exposures" => exposures.sort.to_h { |k, v| [ k, { "ports" => Array(v["ports"]), "protocol" => v["protocol"] } ] },
        "grants" => grants, "egress" => egress }.reject { |key, value| key == "tenant" && value.nil? } # a legacy VM's state is as it was
    end

    # The posture's limits (AccessPosture, ADR 0024): a protected tenant takes no grant from the internet, a private one
    # grants only from protected tenants. modules/access refuses the same in the plan.
    def check_posture(grants)
      return if @posture.nil?

      refused = AccessPosture.refused(@posture, grants)
      return if refused.empty?

      raise ArgumentError, "an instance in a #{@posture} tenant #{AccessPosture.limit(@posture)}: #{refused.map { _1['id'] }.join(', ')}"
    end

    def check_grant(grant, exposures, networks)
      raise ArgumentError, "a grant needs an id" unless ID.match?(grant["id"].to_s) && grant["id"].start_with?("g")
      raise ArgumentError, "grant #{grant['id']} is for #{grant['exposure'].inspect}, which isn't exposed" unless exposures.key?(grant["exposure"])
      raise ArgumentError, "grant #{grant['id']} must be from #{FROM.join(', ')}" unless FROM.include?(grant["from"])
      raise ArgumentError, "grant #{grant['id']}'s reason is too long" if grant["reason"].to_s.length > REASON

      case grant["from"]
      when "instance"
        raise ArgumentError, "grant #{grant['id']}'s source must be an instance name" unless NAME.match?(grant["source"].to_s)
        raise ArgumentError, "grant #{grant['id']}'s source host must be a DNS name" unless HOST.match?(grant["source_host"].to_s)
        raise ArgumentError, "grant #{grant['id']}'s source network must be one of #{networks.join(', ')}" unless networks.include?(grant["source_network"])
      when "network"
        raise ArgumentError, "grant #{grant['id']}'s source must be one of #{networks.join(', ')}" unless networks.include?(grant["source"])
      when "tenant"
        raise ArgumentError, "grant #{grant['id']}'s source must be a new tenant's name" unless Tenants::Roots::NAME.match?(grant["source"].to_s)
      when "internet"
        spec = exposures.fetch(grant["exposure"])
        raise ArgumentError, "an internet grant needs one port, not a range or list" unless spec["ports"].size == 1 && !spec["ports"].first.include?(":")
        raise ArgumentError, "grant #{grant['id']}'s WAN port must be 1 to 65535" unless grant["wan_port"].is_a?(Integer) && (1..65_535).cover?(grant["wan_port"])
      end
    end

    def check_egress(egress)
      raise ArgumentError, "an egress grant needs an id" unless ID.match?(egress["id"].to_s) && egress["id"].start_with?("e")
      raise ArgumentError, "#{egress['alias'].inspect} isn't an OPNsense alias name" unless ALIAS.match?(egress["alias"].to_s) && !egress["alias"].start_with?("opw_") && !NOT_ALIASES.match?(egress["alias"])
      raise ArgumentError, "egress #{egress['id']}'s ports must be a port or a range, such as 443 or 8000:8010" unless port?(egress["ports"].to_s)
      raise ArgumentError, "egress #{egress['id']}'s protocol must be #{PROTOCOLS.join(', ')}" unless PROTOCOLS.include?(egress["protocol"])
      raise ArgumentError, "egress #{egress['id']}'s reason is too long" if egress["reason"].to_s.length > REASON
    end

    def port?(value)
      return false unless value.is_a?(String) && PORT.match?(value)

      value.split(":").map(&:to_i).then { |nums| nums.all? { (1..65_535).cover?(_1) } && (nums.size == 1 || nums[0] < nums[1]) }
    end

    def quote(value) = value.to_s.to_json

    def list(values) = "[#{values.map { quote(_1) }.join(', ')}]"

    def object(pairs) = "{ #{pairs.map { |k, v| "#{k} = #{v}" }.join(', ')} }"

    def aligned(pairs, indent:)
      width = pairs.map { _1.first.length }.max
      pairs.map { |key, value| "#{' ' * indent}#{key.ljust(width)} = #{value}" }.join("\n")
    end
  end
end

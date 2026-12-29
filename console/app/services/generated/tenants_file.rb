module Generated
  # The tenants file (ACCESS-SEGMENTS, ADR 0021 section 5): tf-config/generated/tenants.tfvars, holding the map every
  # root reads as var.tenants: the host root makes port groups from it, the network project VLAN devices, Kea, aliases
  # and rules, and each VM root finds its own tenant's port group in it. One entry per new tenant, by name. interface
  # is OPNsense's identifier for the tenant's assigned interface once the worker has made it (optN), and absent before,
  # which leaves the network project at the VLAN device and VM roots without the port group. The worker and
  # tf-config/bin/tf pass it to every root.
  #
  # An entry is one rail's (TenantRail, ADR 0026), under its key. One whose key is its tenant's name is written as it always
  # was; any other also says its tenant and its alias, which the roots take from the key and the name when it doesn't.
  class TenantsFile
    PATH = "tf-config/generated/tenants.tfvars".freeze
    INTERFACE = /\Aopt\d{1,3}\z/

    # entries: [{ tenant:, name:, posture:, vlan:, subnet:, gateway:, pool: [first, last], parent:, vswitch:, interface: }],
    # with key: and alias: for a rail whose key isn't its tenant's name.
    def self.for(tenants) = of(tenants.reject(&:legacy?).flat_map(&:all_rails))

    def self.of(rails)
      new(entries: rails.sort_by(&:key).map do |r|
        posture = Tenants.posture_for(r.posture)
        { **(r.long_key? ? { key: r.key } : {}), tenant: r.tenant_name, name: r.interface_name, **(r.long_key? ? { alias: r.alias_name } : {}), posture: r.posture, vlan: r.vlan_id,
          subnet: r.cidr, gateway: r.gateway.to_s, pool: r.pool_range.map(&:to_s), parent: posture.parent, vswitch: posture.vswitch, interface: r.interface_identifier }
      end)
    end

    # An entry's key in the file, with its fields' names as symbols or as a change keeps them.
    def self.key_of(entry) = entry.with_indifferent_access.then { _1[:key] || _1[:tenant] }

    attr_reader :entries

    def initialize(entries:)
      entries.each do |e|
        raise ArgumentError, "#{e[:tenant]}: a tenant's interface is an optN identifier" unless e[:interface].nil? || INTERFACE.match?(e[:interface])
        raise ArgumentError, "#{e[:tenant]}: not a new tenant's name" unless Tenants::Roots::NAME.match?(e[:tenant].to_s)
        raise ArgumentError, "#{e[:key]}: not a rail of #{e[:tenant]}'s, with its alias" unless e[:key].nil? || (e[:key] == "#{e[:tenant]}/#{e[:posture]}" && TenantRail::KEY.match?(e[:key]) && e[:alias].present?)
      end
      @entries = entries
    end

    def path = PATH

    # A variable's value, not a declaration.
    def declarations = []

    def content = Header.wrap(body)

    def body
      lines = entries.map do |e|
        fields = { **(e[:key] ? { tenant: e[:tenant] } : {}), name: e[:name], **(e[:key] ? { alias: e[:alias] } : {}), posture: e[:posture], vlan: e[:vlan], subnet: e[:subnet], gateway: e[:gateway], pool: e[:pool],
                   parent: e[:parent], vswitch: e[:vswitch] }
        fields[:interface] = e[:interface] if e[:interface]
        # As terraform fmt writes it (Infra CI checks): keys aligned to the longest, lists with ", ".
        width = fields.keys.map(&:length).max
        body = fields.map { |k, v| "    #{k.to_s.ljust(width)} = #{v.is_a?(Array) ? "[#{v.map(&:to_json).join(', ')}]" : v.to_json}" }
        "  #{self.class.key_of(e).to_json} = {\n#{body.join("\n")}\n  }"
      end
      map = lines.empty? ? "{}" : "{\n#{lines.join("\n\n")}\n}"
      <<~HCL
        # Tenants (ACCESS-SEGMENTS, ADR 0021, ADR 0023): each new tenant's VLAN, /28 and posture, as the console allocated
        # them. The host root makes each port group, and the network project each VLAN device, then, once interface is set,
        # Kea DHCP, the tenant's alias and rules. Change tenants on the console's Tenants page.
        tenants = #{map}
      HCL
    end
  end
end

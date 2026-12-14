module Generated
  # The tenants file (ACCESS-SEGMENTS, ADR 0021 section 5): tf-config/generated/tenants.tfvars, holding the map every
  # root reads as var.tenants: the host root makes port groups from it, the network project VLAN devices, Kea, aliases
  # and rules, and each VM root finds its own tenant's port group in it. One entry per new tenant, by name. interface
  # is OPNsense's identifier for the tenant's assigned interface once the worker has made it (optN), and absent before,
  # which leaves the network project at the VLAN device and VM roots without the port group. The worker and
  # tf-config/bin/tf pass it to every root.
  class TenantsFile
    PATH = "tf-config/generated/tenants.tfvars".freeze
    INTERFACE = /\Aopt\d{1,3}\z/

    # entries: [{ tenant:, name:, posture:, vlan:, subnet:, gateway:, pool: [first, last], parent:, vswitch:, interface: }]
    def self.for(tenants)
      new(entries: tenants.reject(&:legacy?).sort_by(&:key).map do |t|
        posture = Tenants.posture_for(t.posture)
        { tenant: t.key, name: t.interface_name, posture: t.posture, vlan: t.vlan_id, subnet: t.cidr, gateway: t.gateway.to_s,
          pool: t.pool_range.map(&:to_s), parent: posture.parent, vswitch: posture.vswitch, interface: t.interface_identifier }
      end)
    end

    attr_reader :entries

    def initialize(entries:)
      entries.each do |e|
        raise ArgumentError, "#{e[:tenant]}: a tenant's interface is an optN identifier" unless e[:interface].nil? || INTERFACE.match?(e[:interface])
        raise ArgumentError, "#{e[:tenant]}: not a new tenant's name" unless Tenants::Roots::NAME.match?(e[:tenant].to_s)
      end
      @entries = entries
    end

    def path = PATH

    # A variable's value, not a declaration.
    def declarations = []

    def content = Header.wrap(body)

    def body
      lines = entries.map do |e|
        fields = { name: e[:name], posture: e[:posture], vlan: e[:vlan], subnet: e[:subnet], gateway: e[:gateway], pool: e[:pool],
                   parent: e[:parent], vswitch: e[:vswitch] }
        fields[:interface] = e[:interface] if e[:interface]
        # As terraform fmt writes it (Infra CI checks): keys aligned to the longest, lists with ", ".
        width = fields.keys.map(&:length).max
        body = fields.map { |k, v| "    #{k.to_s.ljust(width)} = #{v.is_a?(Array) ? "[#{v.map(&:to_json).join(', ')}]" : v.to_json}" }
        "  #{e[:tenant].to_json} = {\n#{body.join("\n")}\n  }"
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

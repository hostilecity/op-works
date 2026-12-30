# Who reaches whom, from the inbound rules on main, for a tenant's own page (NEW-LOOK): a card for each tenant and its
# connections. Instances still on a legacy /24 are one card, Legacy, for each network. Read for every tenant at once.
class NetworkMap
  # key: a tenant's, or "legacy:<network>". posture: of a tenant with several rails, the protected one's. tenant: its key;
  # Legacy's when all of it is one legacy tenant's, else nil. places: as TenantsList has them.
  Card = Data.define(:key, :name, :posture, :tenant, :places) do
    def legacy? = key.start_with?("legacy:")

    def names = places.map(&:name)
  end
  # One tenant that reaches another: from and to are cards' keys; ports as a rule's file has them, each "443" or "53/udp".
  Reach = Data.define(:from, :to, :ports)

  # list: a TenantsList of every current tenant and instance.
  def initialize(list, tenant_files: ChangeRequest.tenant_access_states_on_main, instance_files: ChangeRequest.access_states_on_main)
    @list = list
    @tenant_files = tenant_files
    @instance_files = instance_files
  end

  def cards
    @cards ||= begin
      tenants = @list.rows.reject(&:legacy?).map { |row| Card.new(key: row.key, name: row.name, posture: lane_of(row.tenant), tenant: row.tenant, places: row.places) }
      legacy = @list.legacy_places
      # A network's card stays while a rule lets it in somewhere, or while a rule on one of its instances does.
      networks = Tenants::POSTURES.select { |network| legacy.key?(network) || allowed.any? { |from, to, _| [ from, to ].include?(legacy_key(network)) } }
      tenants + networks.map { |network| Card.new(key: legacy_key(network), name: networks.many? ? "Legacy #{network}" : "Legacy", posture: network, tenant: @list.legacy_tenants[network], places: legacy.fetch(network, []).sort_by { [ _1.name, _1.state ] }) }
    end
  end

  # Each tenant that reaches another, once, with every port.
  def reaches
    @reaches ||= begin
      known = cards.to_set(&:key)
      found = allowed.select { |from, to, _| from != to && known.include?(from) && known.include?(to) }
      found.group_by { _1.first(2) }.map { |(from, to), all| Reach.new(from:, to:, ports: sorted(all.flat_map(&:last))) }.sort_by { [ _1.from, _1.to ] }
    end
  end

  # The rest of a tenant's rules on main: the ports open to the VPN and to the internet, and the aliases it reaches.
  def vpn_ports(key)
    state = @tenant_files[key].to_h
    sorted(Array(state["rules"]).select { VpnNetwork.source?(_1) }.flat_map { |rule| ports_in(state, rule) })
  end

  def internet_ports(key) = rules_of(key).flat_map { |rules, _| rules }.select { _1["from"] == "internet" }.flat_map { |rule| rule["targets"]&.pluck("wan_port") || [ rule["wan_port"] ] }.compact.map(&:to_s).uniq

  def aliases(key) = rules_of(key).flat_map { |_, egress| egress.pluck("alias") }.uniq

  private

  # Of a tenant with several rails, the protected one's, where its apps are.
  def lane_of(tenant) = tenant.postures.include?("protected") ? "protected" : tenant.posture

  # A tenant's [ inbound, outbound ] rules on main: its file's, and those of its instances that still have their own.
  def rules_of(key)
    own = @instance_files.values.select { _1["network"] == Generated::InstanceFile::TENANT && _1["tenant"] == key }
    [ @tenant_files[key]&.values_at("rules", "egress"), *own.map { _1.values_at("grants", "egress") } ].compact.map { |pair| pair.map(&:to_a) }
  end

  def legacy_key(network) = "legacy:#{network}"

  # Every [from, to, ports] a rule on main allows, those within one tenant and those from or to none left out later.
  def allowed
    @allowed ||= tenant_rules + instance_rules
  end

  def tenant_rules
    @tenant_files.flat_map do |key, state|
      state["rules"].filter_map do |rule|
        from = source(rule) or next
        [ from, key, ports_in(state, rule) ]
      end
    end
  end

  # An access file of an instance's own, from before tenants had theirs.
  def instance_rules
    @instance_files.values.flat_map do |state|
      to = state["network"] == Generated::InstanceFile::TENANT ? state["tenant"] : legacy_key(state["network"])
      state["grants"].to_a.filter_map { |grant| (from = source(grant)) && [ from, to, ports_of(state.dig("exposures", grant["exposure"])) ] }
    end
  end

  # The ports a rule of a tenant's file opens.
  def ports_in(state, rule) = rule["targets"].flat_map { |target| ports_of(state.dig("vms", target["vm"], "ports", target["port"])) }

  def sorted(ports) = ports.uniq.sort_by { |port| [ port.to_i, port ] }

  # The card a rule lets in, or nil for the internet. The VPN has none (vpn_ports).
  def source(rule)
    case rule["from"]
    when "tenant" then TenantRail.tenant_of(rule["source"])
    when "network" then legacy_key(rule["source"])
    when "instance" then legacy_key(rule["source_network"])
    end
  end

  def ports_of(spec)
    protocol = spec.to_h["protocol"].to_s.downcase
    Array(spec.to_h["ports"]).map { |port| "#{port.tr(':', '-')}#{"/#{protocol}" unless protocol.in?([ '', 'tcp' ])}" }
  end
end

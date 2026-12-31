# A tenant's page (NEW-LOOK; mockup tenant-page-v3.html): its banner, who it is connected to and the room it has. What it
# says of the tenant is what its row on Tenants says (TenantsList), so the pages never differ.
module TenantPageHelper
  # The tenant as Tenants lists it.
  def tenant_row = (@tenant_row ||= network_list.rows.find { _1.key == @tenant.key })

  # Its rules, with what open changes would make of them, read once for the page.
  def tenant_rules = (@tenant_rules ||= TenantRules.new(tenant: @tenant))

  # Under the name: its network and addresses, and its state while it isn't ready.
  def tenant_place(page)
    tenant = page.tenant
    if tenant.legacy?
      networks = page.legacy_networks.map { "#{_1} /24" }
      where = networks.any? ? "On the legacy #{networks.to_sentence}" : (page.instances.any? ? "Its network isn't recorded" : "No instances left")
      return safe_join([ tag.span("Legacy", class: "pill off", id: "legacy_tag"), " ", where ])
    end

    state = page.state.last
    where = tenant.several_rails? ? "#{TenantRail.words(tenant.postures).capitalize} rails" : "#{tenant.posture.capitalize} network, #{tenant.cidr}"
    safe_join([ where, (tag.span(", #{state.downcase_first}", id: "tenant_state") unless state == "Ready") ].compact)
  end

  # The banner: the most urgent thing here that needs the owner, as shared/_banner's locals, or nil. What the page's own
  # card about its setup asks for isn't said twice.
  def tenant_banner
    status = tenant_row.status
    return deletion_waits if status.target == :delete && deletion_waits
    return if !status.needs_you? || %i[assign root].include?(status.target)

    go = if status.target == :delete then "Continue"
    elsif status.kind == :wait then "Review"
    else "Look into it"
    end
    { kind: status.kind, title: status.label, detail: status.line, path: tenant_status_path(tenant_row), go: }
  end

  # [ words, path, whether it is this one, how many things in it need the owner ] for each tab. rows: InstancesList's.
  def tenant_tab_links(page, current, rows)
    needing = { "vms" => rows.count { %i[bad warn].include?(_1.status.kind) && !_1.status.target.in?([ :changes ]) && !_1.status.target.is_a?(ChangeRequest) }, "activity" => page.changes_needing_you.size,
                "access" => (tenant_rules.changes.count(&:waiting_for_approval?) unless page.legacy?), "settings" => (1 if tenant_row.status.target == :delete && !deletion_waits) }
    TenantPage::TABS.map { |key, label| [ label, tenant_page_path(page.tenant, tab: key), key == current, needing[key] ] }
  end

  # One tenant, or the internet or the web, beside this one. css and icon: its tile; ports: as the rule has them.
  Neighbour = Data.define(:name, :css, :icon, :ports, :path) do
    # What there is room for; the whole is its title.
    def label = ports.size > 3 ? "#{ports.size} ports" : ports.join(", ")
  end
  # into: who reaches it; out: what it reaches; addresses: how many OPNsense aliases its outbound rules go to.
  Connections = Data.define(:into, :out, :addresses)

  # From the rules on main (NetworkMap): the tenants beside it, the VPN, the internet (a port forward), the web a public tenant reaches,
  # and its rules to aliases.
  def tenant_connections
    @tenant_connections ||= begin
      access = tenant_page_path(@tenant, tab: "access")
      map = NetworkMap.new(network_list)
      cards = map.cards.index_by(&:key)
      beside = lambda do |key, ports|
        card = cards.fetch(key)
        Neighbour.new(name: card.name, css: posture_tile(card.posture).first, icon: posture_tile(card.posture).last, ports:, path: card.tenant ? tenant_page_path(card.tenant) : instances_path)
      end
      reaches = map.reaches
      internet = map.internet_ports(@tenant.key)
      into = reaches.select { _1.to == @tenant.key }.map { beside.(_1.from, _1.ports) }
      vpn = map.vpn_ports(@tenant.key)
      into.unshift(Neighbour.new(name: VpnNetwork::LABEL, css: :gry, icon: :network, ports: vpn, path: access)) if vpn.any?
      into.unshift(Neighbour.new(name: "The internet", css: :gry, icon: :internet, ports: internet, path: access)) if internet.any?
      out = reaches.select { _1.from == @tenant.key }.map { beside.(_1.to, _1.ports) }
      out << Neighbour.new(name: "The web", css: :gry, icon: :cloud, ports: %w[80 443], path: access) if @tenant.postures.any? { AccessPosture.web_egress?(_1) }
      Connections.new(into:, out:, addresses: map.aliases(@tenant.key).size)
    end
  end

  # The rail whose Drop is asked about, when it can be dropped.
  def tenant_rail_to_drop
    rail = @tenant.rail_for(params[:drop].to_s.presence || "none") if @tenant.several_rails?
    RailDrop.new(tenant: @tenant, rail:).then { |drop| drop unless rail.dropping? || drop.blocked } if rail
  end

  # What a tenant with several rails has open (rails-tenant.html): [ from where to where, [[ an instance, its ports ]] ], between
  # its own rails, then from and to other tenants, from the rules on main.
  def tenant_openings
    held = tenant_rules.held.main.to_h
    ports = ->(targets) { targets.map { |t| [ t["vm"], Array(held.dig("vms", t["vm"], "ports", t["port"], "ports")).map { _1.tr(":", "-") }.join(", ") ] } }
    own = TenantRail.between(@tenant.postures).map do |front, behind|
      [ "#{front.capitalize} to #{behind.capitalize}", ports.(Array(held["openings"]).select { @tenant.posture_of(_1["from"]) == front }) ]
    end
    own + Array(held["rules"]).flat_map do |rule|
      rule["targets"].group_by { @tenant.posture_of(held.dig("vms", _1["vm"], "rail")) }.map { |rail, targets| [ "#{TenantAccessRequest.source_label(rule).delete_prefix("tenant ").upcase_first} to #{rail.to_s.capitalize}", ports.(targets) ] }
    end
  end

  # Its instances' rows by rail, in the rails' order, then those whose rail no plan has read.
  def rows_by_rail(rows)
    found = rows.group_by { @tenant.rail_of(_1.instance) }
    @tenant.all_rails.map { |rail| [ rail, found.fetch(rail, []) ] } + (found[nil] ? [ [ nil, found[nil] ] ] : [])
  end

  # The names of the services on an instance, in its row. services: its InstanceService, or nil.
  def tenant_instance_services(services)
    return tag.span("Not read yet", class: "none") if services.nil?

    names_of_what_runs(services).presence || tag.span("Nothing", class: "none")
  end

  def names_of_what_runs(services)
    services.services.to_h.keys.filter_map { |name| (entry = recorded_services[name]) ? (entry.title if entry.card?) : name.humanize }.join(", ")
  end

  # The same on a phone's row, only when there is something to say: what runs there, or its network in a legacy tenant.
  def tenant_instance_fact(instance, page, services)
    return services && names_of_what_runs(services) unless page.legacy?
    return "Tenant #{page.network_tenant.name}" if page.placed?(instance)

    page.legacy_network(instance)&.then { "Legacy #{_1} /24" }
  end

  private

  # What its deletion, or clearing it, waits for, in place of the step he can't take yet, or nil when he can. Unassigning the
  # interface by hand is his at any time.
  def deletion_waits
    return if @tenant.legacy? || @tenant.unassign_by_hand?

    title, detail = @deletion.waits
    { kind: :warn, title:, detail:, path: nil, go: nil } if title
  end

  # The catalog as main last had it; without one that can be read, the services keep their roles' names.
  def recorded_services
    @recorded_services ||= StoredCatalog.catalog&.entries.to_h
  rescue ServiceCatalog::Invalid
    @recorded_services = {}
  end
end

# A tenant's page (NEW-LOOK; mockup tenant-page-v3.html): its banner, who it is connected to and the room it has. What it
# says of the tenant is what its row on Tenants says (TenantsList), and its connections are the Overview's (NetworkMap), so
# the pages never differ.
module TenantPageHelper
  # The tenant as Tenants lists it.
  def tenant_row = (@tenant_row ||= network_list.rows.find { _1.key == @tenant.key })

  # Its rules, read once for the page.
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
    safe_join([ "#{tenant.posture.capitalize} network, #{tenant.cidr}", (tag.span(", #{state.downcase_first}", id: "tenant_state") unless state == "Ready") ].compact)
  end

  # The banner: the most urgent thing here that needs the owner, as shared/_banner's locals, or nil. What the page's own
  # card about its setup asks for isn't said twice.
  def tenant_banner
    status = tenant_row.status
    return if !status.needs_you? || %i[assign root].include?(status.target)

    return deletion_waits if status.target == :delete && deletion_waits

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

  # From the rules on main, as the Overview's map has them, and what that leaves out: the internet (a port forward), the web a
  # public tenant reaches, and its rules to aliases.
  def tenant_connections
    @tenant_connections ||= begin
      access = tenant_page_path(@tenant, tab: "access")
      cards = overview_network.cards.index_by(&:key)
      beside = lambda do |key, ports|
        card = cards.fetch(key)
        Neighbour.new(name: card.name, css: posture_tile(card.posture).first, icon: posture_tile(card.posture).last, ports:, path: network_card_path(card))
      end
      reaches = overview_network.reaches
      internet = on_main(tenant_rules.inbound).select { _1.kind == :internet }.flat_map(&:targets).reject { _1.mark == :add }.filter_map { _1.wan_port&.to_s }.uniq
      into = reaches.select { _1.to == @tenant.key }.map { beside.(_1.from, _1.ports) }
      into.unshift(Neighbour.new(name: "The internet", css: :gry, icon: :internet, ports: internet, path: access)) if internet.any?
      out = reaches.select { _1.from == @tenant.key }.map { beside.(_1.to, _1.ports) }
      out << Neighbour.new(name: "The web", css: :gry, icon: :cloud, ports: %w[80 443], path: access) if AccessPosture.web_egress?(@tenant.posture)
      Connections.new(into:, out:, addresses: on_main(tenant_rules.outbound).select { _1.kind == :alias }.map(&:label).uniq.size)
    end
  end

  # The names of the services on an instance, in its row. services: its InstanceService, or nil.
  def tenant_instance_services(services)
    return tag.span("Not read yet", class: "none") if services.nil?

    names = services.services.to_h.keys.filter_map { |name| (entry = recorded_services[name]) ? (entry.title if entry.card?) : name.humanize }
    names.any? ? names.join(", ") : tag.span("Nothing", class: "none")
  end

  private

  # What its deletion, or clearing it, waits for, in place of the step he can't take yet, or nil when he can. Unassigning the
  # interface by hand is his at any time.
  def deletion_waits
    return if @tenant.unassign_by_hand? || @tenant.legacy?

    why = @deletion.refusal or return
    { kind: :warn, title: @deletion.busy ? "Waiting for tenant #{@deletion.busy.name}" : "Can't #{@tenant.state == "deleting" ? "go on deleting" : "clear"} it yet", detail: why, path: nil, go: nil }
  end

  def on_main(rows) = rows.reject { _1.status == :pending }

  # The catalog as main last had it; without one that can be read, the services keep their roles' names.
  def recorded_services
    @recorded_services ||= StoredCatalog.catalog&.entries.to_h
  rescue ServiceCatalog::Invalid
    @recorded_services = {}
  end
end

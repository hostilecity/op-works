# What the services on an instance must reach out of its tenant, and what the tenant's rules let through already (SERVICE-REACH,
# FR-4.1, FR-6.5; mockups reach-*.html). It reads the console's own records: the catalog's reach lists, the tenant's access file on
# main and the aliases of the last sync. So "in place" means that the rule is there, not that the host answers.
#
# services: { role => its inputs }, those to be installed. candidates: every role the form could still choose, with all that each may
# need, so the form can show the right rows as choices change (reach_controller.js): the rows are drawn once, and needed? says which count.
# form: what was ticked and typed, { row key => { "on" => "1", "alias" => name } }, or nil for a form not sent yet. A row that isn't in
# it isn't added, or with unseen: :ticked is as before the form was sent, for a form whose rows are looked at again before it is sent
# (Request instance's Review).
class ServiceReach
  # needs: the destinations of the catalog it stands for: [[role, ServiceDestination]]. alias_name: the alias a rule would be to.
  # target: for another service of the homelab, where it is: { "tenant", "vm", "port", "ports", "protocol" }.
  # state: :in_place (alias_name: by which rule, or nil by the tenant's posture), :missing, :no_alias (OPNsense has none of its aliases) or :by_hand (note says what to do instead).
  Row = Data.define(:key, :to, :hosts, :port, :protocol, :aliases, :needs, :state, :alias_name, :target, :note)

  # Why nothing can be added now: the tenant, its open change if that is why, and the words.
  Busy = Data.define(:tenant, :change, :words)

  attr_reader :tenant, :services, :family

  # rail: the tenant's that the instance is on (ADR 0026), or nil while a request hasn't chosen one of several.
  def initialize(tenant:, catalog:, rail: nil, family: nil, services: {}, candidates: services.keys, form: nil, unseen: nil)
    @tenant = tenant
    @rail = rail || tenant&.rail
    @catalog = catalog
    @family = family
    @services = services
    @candidates = candidates
    @form = form&.to_h&.deep_stringify_keys
    @unseen = unseen
  end

  # The outbound rule for a host of the catalog, as Add outbound rule's form has it, or nil: none is known, or it is in place.
  def self.rule_for(tenant, host)
    catalog = StoredCatalog.catalog or return
    found = catalog.entries.values.flat_map(&:reach).find { |destination| destination.hosts.values.flatten.include?(host.downcase) } or return
    has = OpnsenseAlias.present.pluck(:name).index_by(&:downcase)
    name = found.aliases.values.flatten.filter_map { has[_1.downcase] }.first or return
    reached = Array(ChangeRequest.tenant_access_state(tenant.key)&.fetch("egress", nil)).any? { _1.values_at("alias", "ports", "protocol") == [ name, found.port, found.protocol ] }
    { aliases: [ name ], ports: found.port, protocol: found.protocol } unless reached
  rescue ServiceCatalog::Invalid
    nil
  end

  # Its rows, each destination once, however many services need it. None for a legacy tenant, whose rules aren't the console's.
  def rows
    @rows ||= catalog.nil? || tenant.nil? || tenant.legacy? ? [] : found.map { |(to, port, protocol), needs| row(to, port, protocol, needs) }
  end

  # The rows these services need, and of those what isn't in place.
  def needed = rows.select { needed?(_1) }

  def open = needed.reject { _1.state == :in_place }

  def in_place = needed.select { _1.state == :in_place }

  def needed?(row) = needs_of(row).any?

  # Whether the install needs it, rather than something later.
  def required?(row) = needs_of(row).any? { !_2.optional }

  # Why, as the first of these services that needs it says it. One that can't do without it goes first.
  def why(row) = (needs_of(row).presence || row.needs).min_by { |_, destination| destination.optional ? 1 : 0 }.last.why_for(@family)

  # What comes of leaving a row out that is needed.
  def without(_row) = "Without it the install fails."

  # Whose traffic a row to another instance lets in, and where.
  def lets_in(row) = "In #{Tenants::Roots.label(row.target['tenant'])}, which then takes traffic from #{tenant.name}"

  # Whether its rule is to be added: ticked, or before the form was sent whatever the install needs.
  def ticked?(row)
    return false if row.state != :missing
    return @form.dig(row.key, "on") == "1" if @form && (@form.key?(row.key) || @unseen != :ticked)

    !busy_for(row) && (needs_of(row).any? ? required?(row) : row.needs.any? { !_2.optional })
  end

  # The alias chosen for a row that has none of its own.
  def chosen_alias(row) = (@form&.dig(row.key, "alias").presence if row.state == :no_alias)

  # The rows whose rules this adds.
  def adding = open.select { ticked?(_1) || chosen_alias(_1) }

  # Why a row's rule can't be added now, or nil: another change has its tenant's file, or that tenant's rules can't be changed at all.
  def busy_for(row)
    return if %i[in_place by_hand].include?(row.state)

    key = row.target ? row.target["tenant"] : tenant.key
    @busy ||= {}
    @busy.fetch(key) { @busy[key] = busy_tenant(key) }
  end

  # The same for the install: only of what it needs. Without that, it goes on as usual.
  def busy = open.select { _1.state == :missing && required?(_1) }.lazy.filter_map { busy_for(_1) }.first

  # What to know of these services where only rules let anything out.
  def notes = AccessPosture.web_egress?(rail&.posture) || tenant.nil? || tenant.legacy? ? [] : services.keys.filter_map { catalog.entries[_1]&.reach_note }

  # Aliases to choose from, for a row without one: all that the last sync found.
  def aliases = (@aliases ||= present.values.map(&:name).sort)

  # The files and the record of a change that adds them (ChangeReach): [[file entry], { "rules" => [...] }], or [[], nil]. ArgumentError
  # with why they can't be, by TenantAccessRequest's own checks.
  def change_parts
    return [ [], nil ] if adding.empty?

    outward, inward = adding.partition { _1.target.nil? }
    wanted = outward.to_h { |row| [ row, { "alias" => checked_alias(row), "ports" => row.port, "protocol" => row.protocol, **({ "rail" => rail.posture } if tenant.several_rails?).to_h } ] }.reject { |_, rule| allowed?(rule) }
    parts = wanted.any? ? [ part(tenant, wanted.values, egress: wanted.values) { |rule| outbound(wanted.key(rule), rule) } ] : []
    inward.group_by { _1.target["tenant"] }.each do |key, list|
      targets = list.map { |row| { "from" => rail.key, "vm" => row.target["vm"], "port" => row.target["port"] } }
      parts << part(Tenant.by_key(key), targets, targets:) { |target| inbound(list[targets.index(target)]) }
    end
    return [ [], nil ] if parts.empty?

    [ parts.map(&:first), { "rules" => parts.flat_map(&:last) } ]
  end

  private

  attr_reader :catalog, :rail

  def found
    @candidates.filter_map { catalog.entries[_1] }.flat_map { |entry| entry.reach.map { [ entry.name, _1 ] } }
               .group_by { |_, destination| [ destination.to_for(@family), destination.port, destination.protocol ] }
  end

  def needs_of(row) = row.needs.select { |role, destination| services.key?(role) && destination.needed?(services[role]) }

  def row(to, port, protocol, needs)
    first = needs.first.last
    names = needs.flat_map { _2.aliases_for(@family) }.uniq
    build = ->(**rest) { Row.new(key: [ to, port, protocol ].join(" ").parameterize, to:, hosts: needs.flat_map { _2.hosts_for(@family) }.uniq, port:, protocol:, aliases: names, needs:, alias_name: nil, target: nil, note: nil, **rest) }
    return build.(**another_service(first)) if first.instance

    has = names.filter_map { present[_1.downcase]&.name }
    return build.(state: :in_place, alias_name: in_place_by(names, port, protocol)) if web?(port, protocol) || in_place_by(names, port, protocol)

    build.(state: has.any? ? :missing : :no_alias, alias_name: has.first || names.first)
  end

  def present = (@present ||= OpnsenseAlias.present.to_a.index_by { _1.name.downcase })

  # A public tenant has HTTP and HTTPS out built in (AccessPosture), but not to another tenant.
  def web?(port, protocol) = AccessPosture.web_egress?(rail.posture) && %w[80 443].include?(port) && protocol == "TCP"

  # Its rail's, on main.
  def egress = (@egress ||= Array(ChangeRequest.tenant_access_state(tenant.key)&.fetch("egress", nil)).select { _1["rail"] == (rail.key if rail.long_key?) })

  def in_place_by(names, port, protocol) = names.find { |name| protocol.split("/").all? { |one| egress.any? { |rule| rule["alias"].to_s.casecmp?(name) && covers?([ rule["ports"] ], port) && rule["protocol"].split("/").include?(one) } } }

  def allowed?(rule) = in_place_by([ rule["alias"] ], rule["ports"], rule["protocol"]).present?

  def covers?(ports, port)
    low, high = port.split(":").map(&:to_i).minmax
    ports.any? { |range| range.to_s.split(":").map(&:to_i).minmax.then { |first, last| first <= low && high <= last } }
  end

  # Fleet Security's API, which the agent reaches at the address of Settings, Integrations: an instance's here, whose tenant then lets this
  # one in (owner, 2026-12-27), or somewhere the console has no say in.
  def another_service(destination)
    url = URI.parse(Integration.for(destination.instance).settings.to_h["url"].to_s)
    instance = Instance.current.where("lower(dns_name) = ?", url.host.to_s.downcase).first if url.host.present?
    return { state: :by_hand, note: "Its address isn't an instance's here. Allow it on the Network tab." } unless instance

    port = url.port.to_s
    return own_service(instance, port) if instance.tenant == tenant.key

    other = Tenant.by_key(instance.tenant)
    return { state: :by_hand, note: "#{instance.name} is in a legacy tenant. Allow it in OPNsense." } if other.nil? || other.legacy?

    exposed = instance.port_exposures.order(:name).find { covers?(_1.ports, port) && _1.protocol.split("/").include?("TCP") }
    return { state: :in_place, alias_name: instance.name } if reached?(other, instance, port)
    return { state: :by_hand, note: "#{instance.name} doesn't expose port #{port}. Expose it first." } unless exposed

    refused = AccessPosture.new(tenant: other, rail: other.rail_of(instance)).source_refusal("tenant", source_tenant: rail)
    return { state: :by_hand, note: refused } if refused

    { state: :missing, target: { "tenant" => other.key, "vm" => instance.name, "port" => exposed.name, "ports" => exposed.ports, "protocol" => exposed.protocol } }
  rescue URI::InvalidURIError
    { state: :by_hand, note: "Its address isn't known. Save it in Settings." }
  end

  # In its own tenant: on its rail everything is reached, and on the one behind it what is exposed.
  def own_service(instance, port)
    behind = tenant.rail_of(instance)
    return { state: :in_place, alias_name: instance.name } if behind&.key == rail.key
    return { state: :by_hand, note: "#{instance.name} is on the #{behind&.posture} rail, which #{rail.posture} never reaches." } unless behind && TenantRail::FRONT[behind.posture] == rail.posture

    state = ChangeRequest.tenant_access_state(tenant.key).to_h
    open = Array(state["openings"]).any? { |opening| opening.values_at("from", "vm") == [ rail.key, instance.name ] && covers?(Array(state.dig("vms", instance.name, "ports", opening["port"], "ports")), port) }
    open ? { state: :in_place, alias_name: instance.name } : { state: :by_hand, note: "#{instance.name} doesn't expose port #{port}. Expose it first." }
  end

  def reached?(other, instance, port)
    state = ChangeRequest.tenant_access_state(other.key).to_h
    Array(state["rules"]).select { _1["from"] == "tenant" && _1["source"] == rail.key }.flat_map { _1["targets"] }
                         .any? { |target| target["vm"] == instance.name && covers?(Array(state.dig("vms", instance.name, "ports", target["port"], "ports")), port) }
  end

  def busy_tenant(key)
    holder = key == tenant.key ? tenant : Tenant.by_key(key)
    request = TenantAccessRequest.new(tenant: holder)
    return Busy.new(tenant: holder, change: request.pending_change, words: nil) if request.pending_change

    request.refusal&.then { Busy.new(tenant: holder, change: nil, words: _1) }
  end

  def checked_alias(row)
    return row.alias_name if row.state == :missing

    present[chosen_alias(row).downcase]&.name || raise(ArgumentError, "OPNsense has no alias #{chosen_alias(row)}: make it there, then Sync now")
  end

  # One tenant's file with its rules: [the file, the rules as the change records them].
  def part(holder, given, **rules)
    added = TenantAccessRequest.new(tenant: holder).adding(**rules)
    ids = added.ids.to_h { |rule, id| [ rule, id ] }
    [ added.file, given.map { |rule| { "id" => ids.fetch(rule), "tenant" => holder.key, **yield(rule) } } ]
  end

  def outbound(row, rule) = { "to" => row.to, **rule }

  def inbound(row) = { "to" => row.to, "from" => rail.key, **row.target.except("tenant") }
end

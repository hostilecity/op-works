# A tenant's Access tab and a VM's Network card (ACCESS-PORTS; mockups access-v4*.html): which drawer or dialog is
# open, the Add inbound rule drawer's sources, the outbound drawer's destinations, and a rule's buttons.
module AccessHelper
  # One choice in a drawer's list. refusal: why it can't be picked. edit: the Edit of the rule that source has already.
  Choice = Data.define(:value, :label, :small, :meta, :icon, :refusal, :edit, :data)

  # Expose's presets (mockup access-v4-expose.html; owner, 2026-12-16: HTTPS, SSH and Custom only): key, label, port,
  # protocol.
  EXPOSE_PRESETS = [ [ "https", "HTTPS", "443", "TCP" ], [ "ssh", "SSH", "22", "TCP" ], [ "custom", "Custom", nil, nil ] ].freeze
  OUTBOUND_PRESETS = [ [ "https", "HTTPS", "443", "TCP" ], [ "smtp", "SMTP", "587", "TCP" ], [ "ssh", "SSH", "22", "TCP" ], [ "custom", "Custom", nil, nil ] ].freeze
  RULE_ICONS = { instance: :instances, tenant: :tenants, network: :network, internet: :internet, alias: :alias, gateway: :gateway }.freeze
  DRAWERS = %w[inbound edit remove note outbound].freeze

  def tenant_access_url(tenant, **query) = tenant_page_path(tenant, tab: "access", **query)

  # The drawer or dialog the tab shows (?drawer=).
  def access_drawer = DRAWERS.include?(params[:drawer].to_s) ? params[:drawer].to_s : nil

  # A field of the refused form, to show it again; else the default.
  def access_value(key, default = nil)
    form = params[:tenant_access_request]
    value = form.is_a?(ActionController::Parameters) ? form[key] : nil
    value.is_a?(String) || value.is_a?(Array) ? value : default
  end

  def rule_icon(kind, size: 16) = icon(RULE_ICONS.fetch(kind), size:)

  # A rule's row (NEW-LOOK): its columns' class, quieter for one its posture has built in, or marked while it is being removed.
  def rule_css(row, css) = [ css, { builtin: "built", removing: "going" }[row.status] ].compact.join(" ")

  # What the rule is from or to, in the colour of its status.
  def rule_tile(row)
    color = if row.status == :gone || row.try(:warning) then :red
    else { active: :grn, builtin: :gry, removing: :gry }.fetch(row.status) { row.change && access_change_kind(row.change) == :warn ? :amb : :blu }
    end
    list_tile(RULE_ICONS.fetch(row.kind), color)
  end

  # Its one status. A change that adds, edits or removes it is where that is acted on.
  def rule_status(row)
    case row.status
    when :builtin then tag.span(safe_join([ icon(:lock, size: 15), tag.span("Built in") ]), class: "stt idle")
    when :gone then list_status(:bad, "Source gone")
    when :active then row.try(:warning) ? list_status(:bad, "Alias missing") : list_status(:ok, "Active")
    else list_status(row.change ? access_change_kind(row.change) : :wait, row.status.to_s.humanize, detail: ("Change ##{row.change.id}" if row.change), path: (change_request_path(row.change) if row.change))
    end
  end

  # An open access change's kind of status: it waits for the owner, couldn't be checked, or goes on by itself.
  def access_change_kind(change)
    return :wait if change.waiting_for_approval?

    change.failed? && !change.merged? ? :warn : :run
  end

  # Whether any rule listed has a note, or a change that edits one: a list without has no column for it.
  def rules_noted?(rows) = rows.any? { _1.note.present? || _1.note_change }

  # Links (or any HTML) as a sentence: "a, b and c".
  def html_sentence(items, last: " and ") = items.size > 1 ? safe_join([ safe_join(items[0..-2], ", "), last, items.last ]) : safe_join(items)

  # A row's button: one TenantAccessRequest operation on a tenant's rules, from this page (origin).
  def rule_button(tenant, values, label, origin:, **options)
    button_to label, change_tenant_access_path(tenant.name), method: :post, params: { tenant_access_request: values, origin: origin.key }, **options
  end

  # The sources a rule into rules' tenant can come from, in the drawer's groups (mockup access-v4-add-inbound.html):
  # [[heading, [Choice]]]. One that has a rule points to its Edit (one rule per source); one the posture refuses says why.
  def inbound_source_groups(rules)
    tenant = rules.tenant
    choice = lambda do |value, label, small, icon, refusal, data = {}|
      held = rules.rule_from(value)
      Choice.new(value:, label:, small:, meta: nil, icon:, refusal: held ? "has a rule" : refusal, edit: held && tenant_access_url(tenant, drawer: "edit", rule: held["id"]), data: { label:, **data })
    end
    tenants = Tenant.current.networked.where(state: "ready").includes(:rails).order(:key).flat_map do |t|
      t.ready_rails.map do |rail|
        choice.("tenant:#{rail.key}", t.several_rails? ? "#{t.name}, #{rail.posture}" : t.name, "#{rail.posture} · #{rail.cidr}", :tenants, t.key == tenant.key ? "same tenant" : rules.source_refusal("tenant", source_tenant: rail)&.delete_suffix("."))
      end
    end
    vms = Instance.current.where.not(dns_name: [ nil, "" ]).order(:name).to_a.then { _1 - Tenant.placed_among(_1) }.map do |vm|
      on = MoveRequest.network_of(vm)
      choice.("instance:#{vm.name}", vm.name, on ? "#{on} /24" : "legacy /24 not known", :instances, rules.source_refusal("instance")&.delete_suffix("."))
    end
    networks = Generated::InstanceFile.networks.keys.map do |key|
      choice.("network:#{key}", "Legacy #{key} /24", Tenants.legacy_subnet(key).to_s, :network, rules.source_refusal("network")&.delete_suffix("."))
    end
    internet = choice.("internet:", "Internet", "port forwards from WAN", :internet, rules.source_refusal("internet") && "not for a #{TenantRail.words(tenant.postures)} tenant", internet: true)
    [ [ "Tenants", tenants ], [ "Instances on a legacy /24", vms ], [ "Networks", networks + [ internet ] ] ]
  end

  # Why none of a tenant's rails may be a source of another's rules, or nil.
  def from_any(target, tenant)
    refusals = tenant.ready_rails.map { target.source_refusal("tenant", source_tenant: _1) }
    refusals.first if refusals.all?
  end

  # The aliases the last sync found, with the ports the tenant reaches each on already (mockup access-v3-add-outbound.html).
  # held: those ports, which the picker refuses again, as TenantAccessRequest does.
  def outbound_alias_choices(rules)
    allowed = rules.outbound.select { _1.kind == :alias && _1.status != :removing }.group_by(&:label)
    OpnsenseAlias.present.order(:name).map do |a|
      held = allowed[a.name].to_a.map(&:ports).uniq
      Choice.new(value: a.name, label: a.name, small: [ a.type_label, a.note ].compact_blank.join(" · "), meta: ("#{held.map { _1.split('/').first }.uniq.join(', ')} allowed" if held.any?),
                 icon: :alias, refusal: nil, edit: nil, data: { held: held.to_json })
    end
  end

  # Every other ready tenant's VMs' exposed ports: an outbound rule to one is a rule from this tenant in that tenant's file.
  def outbound_port_choices(rules)
    reached = rules.outbound.select { _1.kind == :instance && _1.status != :removing }.map(&:id)
    Tenant.current.networked.where(state: "ready").where.not(key: rules.tenant.key).order(:key).flat_map do |other|
      target = TenantRules.new(tenant: other)
      refusal = (target.refusal && "#{other.name}'s rules can't change now") || from_any(target, rules.tenant)&.delete_suffix(".")
      rules_here = rules.tenant.all_rails.filter_map { target.rule_from("tenant:#{_1.key}") }
      target.exposed.map do |t|
        held = rules_here.count { reached.include?("#{other.key}-#{_1['id']}-#{t.key}") } >= rules.tenant.ready_rails.size
        Choice.new(value: "port:#{other.key}:#{t.key}", label: "#{t.vm} · #{t.port}", small: "#{t.ports} · tenant #{other.name}", meta: nil, icon: :instances,
                   refusal: held ? "reached already" : refusal, edit: nil, data: { label: "#{t.vm}'s #{t.port}", ports: t.ports })
      end
    end
  end
end

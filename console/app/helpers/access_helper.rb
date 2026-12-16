# The Access tabs (ACCESS-V3; mockups access-v3*.html): where the page is, the add-rule drawers' choices, and a rule's
# buttons. A page is a VM's (AccessPage with instance) or a tenant's (with tenant); its forms say which (origin), so a
# refused one is shown again on the page it came from.
module AccessHelper
  AccessPage = Data.define(:instance, :tenant) do
    def origin = instance ? "instance:#{instance.id}" : "tenant:#{tenant.key}"

    def key = instance ? "vm-#{instance.id}" : "tenant-#{tenant.key.tr('/', '-')}"
  end

  # One choice in a drawer's source or destination list. refusal: why it can't be picked. data: for the drawer's script.
  Choice = Data.define(:value, :label, :small, :meta, :icon, :refusal, :data)

  # The port presets of each drawer (mockups access-v3-add-inbound.html, access-v3-add-outbound.html): key, label, port,
  # protocol, and the exposure name an inbound one suggests.
  INBOUND_PRESETS = [ [ "https", "HTTPS", "443", "TCP" ], [ "ssh", "SSH", "22", "TCP" ], [ "postgres", "Postgres", "5432", "TCP" ], [ "custom", "Custom", nil, nil ] ].freeze
  OUTBOUND_PRESETS = [ [ "https", "HTTPS", "443", "TCP" ], [ "smtp", "SMTP", "587", "TCP" ], [ "ssh", "SSH", "22", "TCP" ], [ "custom", "Custom", nil, nil ] ].freeze
  RULE_ICONS = { instance: :instances, tenant: :tenants, network: :network, internet: :internet, alias: :alias, gateway: :gateway, block: :ban, nobody: :nobody }.freeze

  def access_url(page, **query)
    query = { tab: "access", **query }.compact
    page.instance ? instance_path(page.instance, **query) : tenant_page_path(page.tenant, **query)
  end

  # The add-rule drawer this page shows: "inbound", "outbound" or "note", from ?add= or the refused form's.
  def access_drawer = %w[inbound outbound note].include?(params[:add].to_s) ? params[:add].to_s : nil

  # A field of the refused form, to show it again; else the default.
  def access_value(key, default = nil)
    value = params[:access_request].is_a?(ActionController::Parameters) ? params[:access_request][key] : nil
    value.is_a?(String) ? value : default
  end

  def rule_icon(kind, size: 16) = icon(RULE_ICONS.fetch(kind), size:)

  # A row's or a warning's button: one AccessRequest operation on its VM's access, from this page.
  def access_button(action, label, page:, **options)
    button_to label, change_access_instance_path(action.instance), method: :post, params: { access_request: action.params, origin: page.origin }, **options
  end

  # The sources an inbound rule of form's VM can come from, in the drawer's groups (mockup access-v3-add-inbound.html):
  # [[heading, [Choice]], ...]. Each the VM's posture doesn't take stays listed, off, saying why in one line; a posture
  # that takes nothing on a legacy /24 (private) shows one line for them all (mockup access-v3-states.html, frame 3).
  def inbound_source_groups(form)
    posture = form.posture
    network = form.in_tenant? ? nil : form.current["network"]
    tenants = form.source_tenants.map do |t|
      Choice.new(value: "tenant:#{t.key}", label: t.name, small: "#{t.posture.capitalize} · #{pluralize(t.vm_count, 'VM')}", meta: "#{t.subnet}/28", icon: :tenants,
                 refusal: posture.source_refusal("tenant", source_tenant: t), data: { label: t.name })
    end
    unless posture.takes_legacy?
      none = Choice.new(value: "none:", label: "None offered", small: nil, meta: nil, icon: :network, refusal: posture.source_refusal("network"), data: { label: "none" })
      return [ [ "Tenants", tenants ], [ "Legacy /24s and their VMs", [ none ] ], [ "Internet", [ internet_choice(posture) ] ] ]
    end
    vms = form.source_instances.map do |vm|
      on = MoveRequest.network_of(vm)
      Choice.new(value: "instance:#{vm.name}", label: vm.name, small: on ? "Legacy #{on}" : "Legacy /24 not known", meta: vm.ipv4, icon: :instances,
                 refusal: posture.source_refusal("instance"), data: { label: vm.name, same_network: (network && on == network).present?, unknown_network: on.nil? })
    end
    networks = Generated::InstanceFile.networks.keys.map do |key|
      Choice.new(value: "network:#{key}", label: "#{key.capitalize} /24", small: "Every VM on it", meta: Tenants.legacy_subnet(key), icon: :network,
                 refusal: posture.source_refusal("network"), data: { label: "the legacy #{key} /24", same_network: network == key })
    end
    [ [ "Tenants", tenants ], [ "VMs on a legacy /24", vms ], [ "Legacy /24s", networks ], [ "Internet", [ internet_choice(posture) ] ] ]
  end

  def internet_choice(posture)
    Choice.new(value: "internet:", label: "Internet (port forward)", small: "From OPNsense's WAN address", meta: nil, icon: :internet,
               refusal: posture.source_refusal("internet"), data: { label: "the internet", internet: true })
  end

  # The destinations an outbound rule of holder's VM (or its tenant) can go to (mockup access-v3-add-outbound.html):
  # the aliases the last sync found, with the ports the tenant reaches each on already, and every other VM's exposed ports.
  def outbound_alias_choices(rules)
    allowed = rules.outbound.select { _1.kind == :alias && _1.status != :removing }.group_by(&:label)
    OpnsenseAlias.present.order(:name).map do |a|
      Choice.new(value: "alias:#{a.name}", label: a.name, small: [ a.type_label, a.description ].compact_blank.join(" · "),
                 meta: allowed[a.name]&.map { _1.ports.split("/").first }&.uniq&.then { "#{_1.join(', ')} allowed" }, icon: :alias, refusal: nil, data: { label: a.name })
    end
  end

  def outbound_port_choices(holder)
    source = AccessRequest.new(instance: holder)
    mine = source.in_tenant? ? Tenant.placed_among(Instance.current.where(tenant: source.tenant&.placement_keys.to_a)).map(&:name) : [ holder.name ]
    files = AccessRules.files
    Instance.current.where(name: files.keys).where.not(name: holder.name).order(:name).flat_map do |vm|
      state = files[vm.name].after || {}
      next [] if state["exposures"].blank?

      target = AccessRequest.new(instance: vm)
      # From a VM on a legacy /24 to another on the same one: OPNsense never sees it, so the drawer asks to confirm.
      same = !source.in_tenant? && !target.in_tenant? && source.current["network"].present? && target.current["network"] == source.current["network"]
      refusal = if mine.include?(vm.name) then "Same tenant: already allowed."
      elsif target.refusal then target.refusal
      else target.posture.source_refusal(source.in_tenant? ? "tenant" : "instance", source_tenant: source.in_tenant? ? source.tenant : nil)
      end
      state["exposures"].sort.map do |exposure, spec|
        ports = "#{Array(spec['ports']).join(', ')}/#{spec['protocol'].to_s.downcase}"
        Choice.new(value: "port:#{vm.name}:#{exposure}", label: "#{vm.name} · #{exposure}", small: safe_join([ ports, " · ", tenant_label(vm.tenant) ]), meta: nil, icon: :instances,
                   refusal:, data: { label: "#{vm.name}'s #{exposure}", ports:, same_network: same, file: Generated::AccessFile.path_for(vm.name), submit_label: target.submit_label,
                                     change_label: target.joining? ? "joins change ##{target.pending_change.id}, waiting for approval" : "new change" })
      end
    end
  end
end

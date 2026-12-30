# A tenant's Network tab (ACCESS-PORTS; mockups access-v4-tenant.html, access-v4-tenant-states.html): its inbound rules,
# each a source and its targets (VM ports), and its outbound rules, read from its access file as main has it and as its
# open change would leave it. Read-only: each row's actions are TenantAccessRequest operations.
#
# An inbound rule is Active (on main), Pending (only in the change), Editing (in both, changed), Removing (on main, gone
# from the change) or Source gone (from a VM retired since). Built-in rows (AccessPosture) come last.
#
# A tenant whose VMs still have their own access files (before its migration, AccessMigration) shows them as the
# migration would write them, read-only; so does a legacy tenant, whose VMs keep their files.
class TenantRules
  # A target: a VM's port, its ports as words, its WAN port (from the internet), and :add or :rm while a change edits it.
  # rail: of a tenant with several, the one its VM is on, where it is picked from.
  Target = Data.define(:vm, :port, :ports, :wan_port, :mark, :rail) do
    def initialize(rail: nil, **rest) = super

    def key = "#{vm}/#{port}"
  end
  # An inbound row. kind: tenant, network, instance or internet (the icon). change: the open change for a row it touches.
  # note_change: the open change, when it edits the note (shown as pending on the note).
  Inbound = Data.define(:id, :kind, :label, :detail, :targets, :note, :status, :change, :rule, :note_change) do
    def builtin? = status == :builtin

    def name = "#{label}'s rule"
  end
  # An outbound row: an alias (kind :alias), another tenant's VM port it reaches (kind :instance, with that tenant's
  # rule), or a built-in one. remove: [tenant, params] of the TenantAccessRequest that removes it.
  Outbound = Data.define(:id, :kind, :label, :detail, :ports, :service, :note, :status, :change, :remove, :rule, :tenant, :warning, :note_change) do
    def builtin? = status == :builtin
  end

  SERVICES = { "22" => "ssh", "25" => "smtp", "53" => "dns", "80" => "http", "123" => "ntp", "443" => "https", "465" => "smtps", "587" => "smtp",
               "3306" => "mysql", "5432" => "postgres", "6379" => "redis", "8080" => "http-alt", "9100" => "metrics" }.freeze

  attr_reader :tenant

  def initialize(tenant:)
    @tenant = tenant
  end

  def legacy? = tenant.legacy?

  # Of a tenant with several rails, its public one's when it has one: what is built in for the web is that rail's.
  def posture = (@posture ||= AccessPosture.new(tenant: legacy? ? nil : tenant))

  # Why no rule can be from a source, on any of its rails, or nil. source_tenant: a tenant, or one of its rails.
  def source_refusal(kind, source_tenant: nil, source: nil) = AccessPosture.refusal(tenant, kind, source_tenant:, source:)

  def form = (@form ||= TenantAccessRequest.new(tenant:))

  def migration = (@migration ||= AccessMigration.new(tenant:))

  # Why nothing can be changed here, or nil: a legacy tenant, its VMs' own files not migrated yet, an open change, ...
  def refusal = form.refusal

  # Its VMs still holding their own files: the tab shows them as the migration would, and offers it.
  def unmigrated? = !legacy? && form.unmigrated.any?

  # Its VMs as main has them.
  def vms = form.vms

  def held
    @held ||= if legacy?
      states = ChangeRequest.access_states_on_main
      converted = AccessMigration.convert(tenant.key, Instance.current.where(tenant: tenant.key).order(:name).filter_map { |vm| (s = states[vm.name]) && [ vm.name, s ] })
      TenantAccessRequest::Held.new(main: converted, after: converted, change: nil)
    elsif unmigrated?
      converted = migration.files.any? ? AccessMigration.convert(tenant.key, migration.files.map { |vm, s| [ vm.name, s ] }) : nil
      TenantAccessRequest::Held.new(main: converted, after: converted, change: nil)
    else
      form.held
    end
  end

  def inbound
    @inbound ||= begin
      main, after = held.main.to_h, (held.after || {}).to_h
      by_id(main["rules"], after["rules"]).map do |rule, was, is|
        status = status_of(was, is)
        status = :gone if status != :removing && rule["from"] == "instance" && !current_names.include?(rule["source"])
        kind, label, detail = source_of(rule)
        Inbound.new(id: rule["id"], kind:, label:, detail: status == :gone ? "retired" : detail, targets: targets_of(was, is, status, main, after), note: rule["reason"], status:,
                    change: %i[pending editing removing].include?(status) ? held.change : nil, rule:, note_change: note_change(was, is))
      end
    end
  end

  def inbound_builtins
    posture.inbound_builtins.map do |b|
      target = b.ports == "Any" ? Target.new(vm: "Every instance", port: nil, ports: "all ports", wan_port: nil, mark: nil) : Target.new(vm: "Every instance", port: b.service, ports: b.ports, wan_port: nil, mark: nil)
      Inbound.new(id: nil, kind: b.kind, label: b.label, detail: b.detail, targets: [ target ], note: nil, status: :builtin, change: nil, rule: nil, note_change: nil)
    end
  end

  def outbound = (@outbound ||= egress_rows + into_others)

  def outbound_builtins
    posture.outbound_builtins.map do |b|
      Outbound.new(id: nil, kind: b.kind, label: b.label, detail: b.detail, ports: b.ports, service: b.service, note: b.note, status: :builtin, change: nil, remove: nil, rule: nil, tenant: nil, warning: nil, note_change: nil)
    end
  end

  # The open changes the lists show, oldest first: a bar names each.
  def changes = (inbound + outbound).filter_map(&:change).uniq.sort_by(&:id)

  # Every port the tenant's VMs expose, for a rule's targets: [Target], by VM then port.
  def exposed
    @exposed ||= PortExposure.where(instance: vms).includes(:instance).sort_by { [ _1.instance.name, _1.name ] }.map do |e|
      Target.new(vm: e.instance.name, port: e.name, ports: e.label, wan_port: nil, mark: nil, rail: (tenant.rail_of(e.instance)&.label if tenant.several_rails?))
    end
  end

  # The rule from a source ("tenant:fleet"), in the change's file or main's: one per source.
  def rule_from(value)
    from, source = value.to_s.split(":", 2)
    (held.after || held.main).to_h["rules"].to_a.find { _1["from"] == from && (from == "internet" || _1["source"] == source) }
  end

  def self.service(ports) = SERVICES[ports.to_s.split(":").first] || "port #{ports.to_s.tr(':', '-')}"

  private

  def current_names = (@current_names ||= Instance.current.pluck(:name).to_set)

  # [rule, on main, in the change] for each rule of either list, by id: main's order, then the change's new ones.
  def by_id(before, after)
    was = Array(before).index_by { _1["id"] }
    is = Array(after).index_by { _1["id"] }
    (was.keys | is.keys).map { [ is[_1] || was[_1], was[_1], is[_1] ] }
  end

  # The open change when it changes a rule's note (on main and in the change, the notes differing).
  def note_change(was, is) = was && is && was["reason"].to_s != is["reason"].to_s ? held.change : nil

  # A change of the note alone leaves the rule Active: its note shows as pending instead (note_change).
  def status_of(was, is)
    return :pending unless was
    return :removing unless is

    was.except("reason") == is.except("reason") ? :active : :editing
  end

  # The targets as the change leaves them, and those it takes away, each marked while an edit is open.
  def targets_of(was, is, status, main, after)
    before = Array(was&.dig("targets")).index_by { _1["id"] }
    now = Array(is&.dig("targets")).index_by { _1["id"] }
    (before.keys | now.keys).map do |id|
      t = now[id] || before[id]
      mark = if status == :editing then (before[id] ? (now[id] ? nil : :rm) : :add)
      elsif status == :removing then :rm
      end
      spec = after.dig("vms", t["vm"], "ports", t["port"]) || main.dig("vms", t["vm"], "ports", t["port"]) || {}
      Target.new(vm: t["vm"], port: t["port"], ports: words(spec), wan_port: t["wan_port"], mark:)
    end
  end

  def words(spec) = spec["ports"] ? "#{Array(spec['ports']).map { _1.tr(':', '-') }.join(', ')}/#{spec['protocol'].to_s.downcase}" : ""

  def source_of(rule)
    case rule["from"]
    when "tenant"
      source = TenantRail.by_key(rule["source"])
      [ :tenant, "Tenant #{TenantRail.label(rule['source'])}", source ? "#{source.posture} · #{source.subnet}/28" : "tenant" ]
    when "network"
      return [ :network, VpnNetwork::LABEL, VpnNetwork::DETAIL ] if VpnNetwork.source?(rule)

      [ :network, "Legacy #{rule['source']} /24", Tenants.legacy_subnet(rule["source"]) || "every instance on it" ]
    when "instance" then [ :instance, rule["source"].to_s, "legacy instance · #{rule['source_network'] || 'unknown'} /24" ]
    else [ :internet, "Internet", "port forwards from WAN" ]
    end
  end

  def egress_rows
    main, after = held.main.to_h, (held.after || {}).to_h
    by_id(main["egress"], after["egress"]).map do |e, was, is|
      status = status_of(was, is)
      warning = "Not in OPNsense at the last sync: recreate it, or remove this rule." if status != :removing && !aliases.key?(e["alias"])
      Outbound.new(id: e["id"], kind: :alias, label: e["alias"], detail: ("From #{tenant.posture_of(e["rail"])}" if tenant.several_rails?), ports: "#{e['ports'].to_s.tr(':', '-')}/#{e['protocol'].to_s.downcase}", service: self.class.service(e["ports"]),
                   note: e["reason"], status:, change: status == :active ? nil : held.change,
                   remove: [ tenant, { "operation" => "unegress", "id" => e["id"] } ], rule: nil, tenant: nil, warning:, note_change: note_change(was, is))
    end
  end

  # Other tenants' rules from this tenant: each target a VM port it reaches there, removed by editing that rule.
  def into_others
    return [] if legacy?

    Tenant.current.networked.where.not(key: tenant.key).order(:key).flat_map do |other|
      held = TenantAccessRequest.held(other.key)
      main, after = held.main.to_h, (held.after || {}).to_h
      by_id(main["rules"], after["rules"]).select { |rule, _, _| rule["from"] == "tenant" && TenantRail.tenant_of(rule["source"]) == tenant.key }.flat_map do |rule, was, is|
        targets_of(was, is, status_of(was, is), main, after).map do |t|
          status = t.mark == :add || !was ? :pending : (t.mark == :rm || !is ? :removing : :active)
          left = Array(is&.dig("targets")).reject { "#{_1['vm']}/#{_1['port']}" == t.key }.map { "#{_1['vm']}/#{_1['port']}" }
          Outbound.new(id: "#{other.key}-#{rule['id']}-#{t.key}", kind: :instance, label: t.vm, detail: "instance in tenant #{other.name}#{", from #{tenant.posture_of(rule["source"])}" if tenant.several_rails?}", ports: t.ports, service: t.port,
                       note: rule["reason"], status:, change: status == :active ? nil : held.change,
                       remove: [ other, { "operation" => "edit_rule", "id" => rule["id"], "targets" => left } ], rule:, tenant: other, warning: nil, note_change: nil)
        end
      end
    end
  end

  def aliases = (@aliases ||= OpnsenseAlias.present.index_by(&:name))
end

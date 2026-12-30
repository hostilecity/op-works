# A VM's Network card on its Overview (ACCESS-PORTS; mockups access-v4-vm.html, access-v4-vm-states.html): each port
# it exposes and the sources whose rules reach it, from its tenant's rules as main has them and as an open change would
# leave them. No outbound summary and no rules here: those are the tenant's Network tab's. A VM on a legacy /24 is
# read-only, its own access file's ports shown as they are.
class NetworkCard
  # A port: its name, its ports as words, and the rules' sources reaching it ([TenantRules::Inbound]). exposed: a row of
  # the console's (removable); a port only a rule names (before a migration saved it) is shown, never removed here.
  # rail: the rail in front that reaches it (ADR 0026), or nil. change: the open change that exposes or closes it.
  Port = Data.define(:name, :ports, :sources, :exposed, :rail, :change) do
    def initialize(rail: nil, change: nil, **rest) = super
  end
  # A source reaching a port: its rule's row, and whether an open change only adds it (a new rule, or a target added).
  Source = Data.define(:row, :pending)

  attr_reader :instance

  def initialize(instance:)
    @instance = instance
  end

  def form = (@form ||= ExposeRequest.new(instance:))

  # Its tenant (a new one), or nil on a legacy /24.
  def tenant = form.tenant

  def refusal = form.refusal

  def rules = (@rules ||= TenantRules.new(tenant:))

  def ports
    @ports ||= begin
      rows = tenant ? rules.inbound.reject { _1.status == :removing } : legacy_rows
      reaching = lambda do |name|
        rows.filter_map do |row|
          target = row.targets.find { _1.vm == instance.name && _1.port == name && _1.mark != :rm } or next
          Source.new(row:, pending: row.status == :pending || target.mark == :add)
        end
      end
      own = instance.port_exposures.to_a
      named = rows.flat_map(&:targets).select { _1.vm == instance.name && _1.mark != :rm }.uniq(&:port).reject { |t| own.any? { _1.name == t.port } }
      reached = RailOpenings.of(tenant.key, instance.name).to_h { [ _1["port"], tenant.posture_of(_1["from"]) ] } if tenant&.several_rails?
      own.map { Port.new(name: _1.name, ports: _1.label, sources: reaching.(_1.name), exposed: true, rail: reached.to_h[_1.name], change: (exposing if exposing&.exposure.to_h["name"] == _1.name)) } + coming +
        named.map { Port.new(name: _1.port, ports: _1.ports, sources: reaching.(_1.port), exposed: false) } +
        (tenant ? [] : legacy_unreached(rows))
    end
  end

  # The open change that exposes a port here or closes one (RAILS-CREATE), or nil.
  def exposing = (defined?(@exposing) ? @exposing : (@exposing = ExposeRequest.pending(tenant, instance)))

  # The one it exposes: there once it is applied, and only said until then.
  def coming
    said = exposing&.exposure
    return [] unless said && said["operation"] == "expose" && instance.port_exposures.none? { _1.name == said["name"] }

    [ Port.new(name: said["name"], ports: PortExposure.new(said.slice("ports", "protocol")).label, sources: [], exposed: false, rail: tenant.posture_of(said["opens"].first["from"]), change: exposing) ]
  end

  # SSH from the management network, which its tenant's rules have built in (AccessPosture), or none on a legacy /24.
  def management = tenant ? rules.inbound_builtins.select { _1.kind == :network } : []

  # The tenant's name, for "Nobody outside <tenant>".
  def scope = tenant&.name || instance.tenant_label

  # Which presets it exposes already: Expose's preset is disabled and tagged.
  def exposed_as(port, protocol) = instance.port_exposures.find { _1.ports == [ port ] && _1.protocol == protocol }&.name

  private

  # Its own access file, read as rules (AccessMigration.convert), on a legacy /24.
  def legacy_state = (@legacy_state ||= ChangeRequest.access_state(instance)&.then { AccessMigration.convert(instance.tenant, [ [ instance.name, _1 ] ]) })

  def legacy_rows
    state = legacy_state or return []
    state["rules"].map do |rule|
      targets = rule["targets"].map do |t|
        spec = state.dig("vms", t["vm"], "ports", t["port"]) || {}
        TenantRules::Target.new(vm: t["vm"], port: t["port"], ports: "#{Array(spec['ports']).map { _1.tr(':', '-') }.join(', ')}/#{spec['protocol'].to_s.downcase}", wan_port: t["wan_port"], mark: nil)
      end
      TenantRules::Inbound.new(id: rule["id"], kind: rule["from"].to_sym, label: TenantAccessRequest.source_label(rule).upcase_first, detail: nil, targets:, note: rule["reason"], status: :active, change: nil, rule:, note_change: nil)
    end
  end

  # Its file's ports no grant reaches.
  def legacy_unreached(rows)
    targeted = rows.flat_map { _1.targets.map(&:port) }
    legacy_state.to_h.dig("vms", instance.name, "ports").to_h.except(*targeted).map do |name, spec|
      Port.new(name:, ports: "#{Array(spec['ports']).map { _1.tr(':', '-') }.join(', ')}/#{spec['protocol'].downcase}", sources: [], exposed: false)
    end
  end
end

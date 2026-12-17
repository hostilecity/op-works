# The Access tabs' rule lists (ACCESS-V3; mockups access-v3.html, access-v3-tenant.html, access-v3-states.html): each
# access file as main has it and as its open change would leave it, read as inbound and outbound rules like a cloud
# firewall's. A rule is Active (on main), Pending (in the open change) or Removing (on main, gone in the open change);
# built-in rows (AccessPosture) come last. Read-only: each row's Remove and Edit note are AccessRequest operations.
#
# One VM's page (for: an AccessRequest of it): who may reach it, and what it, or its tenant, may reach. A tenant's page
# (tenant_page:): the same for all its VMs, each inbound row naming its VM, and what it may reach in other tenants.
class AccessRules
  # An operation a row offers: posted to the access of instance, with params (AccessRequest's).
  Action = Data.define(:instance, :params)
  # A warning on a row, with its fix: level :bad or :warn, the pill's words, the line under the source, and the button.
  Warning = Data.define(:level, :pill, :text, :fix_label, :fix)
  # A row. status: :active, :pending, :removing or :builtin. change: the open change, for Pending and Removing. edit: the
  # rule's id and VM for Edit note, remove: an Action; neither for a built-in or a Removing row.
  Rule = Data.define(:key, :ports, :service, :kind, :label, :detail, :note, :status, :change, :warning, :edit, :remove, :vm) do
    def name = "#{ports} #{label}"
  end
  # A file's state on main and as its open change leaves it (nil: deleted), and that change.
  Held = Data.define(:main, :after, :change)

  SERVICES = { "22" => "ssh", "25" => "smtp", "53" => "dns", "80" => "http", "123" => "ntp", "443" => "https", "465" => "smtps", "587" => "smtp",
               "3306" => "mysql", "5432" => "postgres", "6379" => "redis", "8080" => "http-alt", "9100" => "metrics" }.freeze

  attr_reader :posture

  # form: the page VM's AccessRequest (its refusal hides each row's actions). tenant_page: a TenantPage.
  def initialize(form: nil, tenant_page: nil)
    @form = form
    @page = tenant_page
    @posture = form ? form.posture : AccessPosture.new(tenant: tenant_page.legacy? ? nil : tenant_page.tenant)
  end

  def inbound = (@inbound ||= sort(vms.flat_map { inbound_of(_1, scoped: @page.present?) }))

  def outbound = (@outbound ||= sort(egress_rows + (@page ? [] : grants_elsewhere)))

  # On a tenant's page: the grants it, or one of its VMs, holds on other tenants' VMs.
  def into_others = (@into_others ||= sort(grants_elsewhere))

  def inbound_builtins = rule_builtins(posture.inbound_builtins(scope: @page && "every VM"), "in")

  def outbound_builtins = rule_builtins(posture.outbound_builtins, "out")

  # The open changes the lists show, oldest first: the pending-change bar names each.
  def changes = (inbound + outbound + (@page ? into_others : [])).filter_map(&:change).uniq.sort_by(&:id)

  def pending_count = changes.size

  # The VM whose access file keeps the tenant's outbound rules (for: the page VM in a tenant, or a new tenant's page): the
  # one whose file holds some already, so they stay in one file as VMs come and go; else the first by name. The page VM
  # itself on a legacy /24; nil on a legacy tenant's page, or a tenant with no VM on its network. A file of the tenant's
  # own would be better (spec access-v3.md, part 2): this one goes with its VM when it's retired or moved.
  def egress_holder
    return @egress_holder if defined?(@egress_holder)

    @egress_holder = if @page then (@page.legacy? ? nil : self.class.egress_holder(vms.select { Tenant.placed?(_1) }, files))
    elsif @form.in_tenant? then self.class.egress_holder([ @form.instance, *tenant_vms ], files)
    else @form.instance
    end
  end

  def self.egress_holder(vms, files)
    vms = vms.uniq(&:name).sort_by(&:name)
    vms.find { |vm| (held = files[vm.name]) && (held.main.to_h["egress"].present? || held.after.to_h["egress"].present?) } || vms.first
  end

  # Every access file as main has it and as its open change would leave it, by VM name: two queries.
  def self.files
    migrated = ChangeRequest.migrated_paths # a file a merged migration deleted since is no longer on main (ACCESS-PORTS)
    merged = ChangeRequest.vm_access.select("DISTINCT ON (target_path) change_requests.*").where.not(merged_at: nil)
                          .order(:target_path, merged_at: :desc, id: :desc).reject { |change| migrated[change.target_path]&.then { _1 > change.merged_at } }.index_by(&:instance_name)
    pending = ChangeRequest.vm_access.pending.to_a.reject(&:merged?).index_by(&:instance_name)
    (merged.keys | pending.keys).to_h do |name|
      main = merged[name]&.files&.first&.dig("access", "state")
      change = pending[name]
      [ name, Held.new(main:, after: change ? change.files.first.dig("access", "state") : main, change:) ]
    end
  end

  private

  def files = (@files ||= self.class.files)

  def vms = @page ? (@page.instances + @page.namesake_vms).uniq(&:name).sort_by(&:name) : [ @form.instance ]

  def form_of(vm) = (@forms ||= {})[vm.name] ||= (@form&.instance&.name == vm.name ? @form : AccessRequest.new(instance: vm))

  def file_of(vm)
    file = files[vm.name] || Held.new(main: nil, after: nil, change: nil)
    # The page VM's main state as AccessRequest reads it: written as its tenant's once it moved.
    vm == @form&.instance ? file.with(main: @form.current, after: file.change ? file.after : @form.current) : file
  end

  def actionable?(vm) = form_of(vm).refusal.nil?

  # Pending first, then Active, then Removing; each kept in file order.
  def sort(rules) = rules.each_with_index.sort_by { |rule, i| [ { pending: 0, active: 1, removing: 2 }.fetch(rule.status), i ] }.map(&:first)

  def status_of(before, after) = before && after ? :active : (after ? :pending : :removing)

  def inbound_of(vm, scoped:)
    file = file_of(vm)
    before, after = file.main.to_h, (file.after || {}).to_h
    exposures = before.fetch("exposures", {}).merge(after.fetch("exposures", {}))
    exposures.sort.flat_map do |exposure, spec|
      grants = by_id(before["grants"], after["grants"]).select { |grant, _, _| grant["exposure"] == exposure }
      ports = "#{Array(spec['ports']).join(', ')}/#{spec['protocol'].to_s.downcase}"
      service = [ exposure, (scoped ? "on #{vm.name}" : nil) ].compact.join(" · ")
      if grants.empty?
        status = status_of(before.dig("exposures", exposure), after.dig("exposures", exposure))
        next [ rule(key: "#{vm.name}-#{exposure}", ports:, service:, kind: :nobody, label: "Nobody yet", detail: "exposed, no one allowed", note: nil, status:, file:, vm:,
                    remove: Action.new(vm, { "operation" => "remove_inbound", "name" => exposure }), edit: false) ]
      end

      grants.map do |grant, was, is|
        status = status_of(was, is)
        kind, label, detail = source_of(grant)
        detail = "retired" if form_of(vm).gone_source?(grant)
        rule(key: "#{vm.name}-#{grant['id']}", ports:, service:, kind:, label:, detail:, note: grant["reason"], status:, file:, vm:,
             warning: (inbound_warning(vm, grant, label) unless status == :removing), remove: Action.new(vm, { "operation" => "remove_inbound", "id" => grant["id"] }), edit: grant["id"])
      end
    end
  end

  # [rule, on main, in the change] for each rule of either list, by id: main's order, then the change's new ones.
  def by_id(before, after)
    was = Array(before).index_by { _1["id"] }
    is = Array(after).index_by { _1["id"] }
    (was.keys | is.keys).map { [ is[_1] || was[_1], was[_1], is[_1] ] }
  end

  def source_of(grant)
    case grant["from"]
    when "tenant"
      tenant = Tenant.current.networked.find_by(key: grant["source"].to_s)
      [ :tenant, grant["source"].to_s, tenant ? "#{tenant.posture} tenant · #{tenant.subnet}/28" : "tenant" ]
    when "network" then [ :network, "Legacy #{grant['source']} /24", Tenants.legacy_subnet(grant["source"]) || "every VM on it" ]
    when "instance" then [ :instance, grant["source"].to_s, "legacy #{grant['source_network'] || 'unknown'}" ]
    else [ :internet, "Internet", "port forward from WAN port #{grant['wan_port']}" ]
    end
  end

  def inbound_warning(vm, grant, label)
    form = form_of(vm)
    fix = Action.new(vm, { "operation" => "remove_inbound", "id" => grant["id"] })
    if form.gone_source?(grant)
      Warning.new(:bad, "Stale", "#{label} was retired.", "Remove this rule", fix)
    elsif form.own_tenant_grant?(grant)
      Warning.new(:warn, "Not needed", "#{vm.name} is in tenant #{label}, whose VMs reach each other already.", "Remove this rule", fix)
    elsif form.same_network?(grant)
      Warning.new(:warn, "Not enforced", "#{label} is on #{vm.name}'s own /24, so OPNsense never sees this traffic. It works until one of them moves.", nil, nil)
    end
  end

  # The egress the page's VM (on a legacy /24) or its tenant may reach: every file of the tenant's VMs holds some.
  def egress_rows
    holders = @page ? vms : (@form.in_tenant? ? [ @form.instance, *tenant_vms ] : [ @form.instance ])
    holders.uniq(&:name).flat_map do |vm|
      file = file_of(vm)
      by_id(file.main.to_h["egress"], (file.after || {}).to_h["egress"]).map do |egress, was, is|
        status = status_of(was, is)
        found = aliases[egress["alias"]]
        held = if @page then ("from #{vm.name}" if @page.legacy?)
        elsif vm != @form.instance then "in #{vm.name}'s file"
        end
        warning = if status != :removing && found.nil?
          missing = "#{egress['alias']} wasn't in OPNsense at the last sync, so the next plan fails. Recreate it in OPNsense"
          actionable?(vm) ? Warning.new(:bad, "Alias missing", "#{missing}, or", "remove this rule", Action.new(vm, { "operation" => "unegress", "id" => egress["id"] })) : Warning.new(:bad, "Alias missing", "#{missing}.", nil, nil)
        end
        rule(key: "#{vm.name}-#{egress['id']}", ports: "#{egress['ports']}/#{egress['protocol'].to_s.downcase}", service: service(egress["ports"]), kind: :alias,
             label: egress["alias"], detail: held, note: egress["reason"], status:, file:, vm:, warning:, remove: Action.new(vm, { "operation" => "unegress", "id" => egress["id"] }), edit: egress["id"])
      end
    end
  end

  # The other VMs of the page VM's tenant, whose files hold some of the tenant's egress.
  def tenant_vms = Tenant.placed_among(Instance.current.where(tenant: @form.tenant&.placement_keys.to_a).where.not(id: @form.instance.id).order(:name))

  # Grants on other VMs whose source is the tenant (a new one), or the page's VM or one of the tenant's VMs still on a
  # legacy /24: what it may reach there.
  def grants_elsewhere
    mine = vms.map(&:name)
    tenant_key = @page ? (@page.legacy? ? nil : @page.key) : (@form.in_tenant? ? @form.tenant&.key : nil)
    others = Instance.current.where(name: files.keys - mine).index_by(&:name)
    files.sort.flat_map do |name, file|
      vm = others[name] or next []
      before, after = file.main.to_h, (file.after || {}).to_h
      by_id(before["grants"], after["grants"]).filter_map do |grant, was, is|
        next unless (grant["from"] == "tenant" && tenant_key && grant["source"] == tenant_key) || (grant["from"] == "instance" && mine.include?(grant["source"]))

        spec = after.dig("exposures", grant["exposure"]) || before.dig("exposures", grant["exposure"]) || {}
        held = grant["from"] == "instance" && @page ? "from #{grant['source']}" : nil
        rule(key: "#{name}-#{grant['id']}", ports: "#{Array(spec['ports']).join(', ')}/#{spec['protocol'].to_s.downcase}", service: "#{grant['exposure']} · on #{name}",
             kind: :instance, label: name, detail: [ "a VM's exposed port", held ].compact.join(" · "), note: grant["reason"], status: status_of(was, is), file:, vm:,
             remove: Action.new(vm, { "operation" => "revoke", "id" => grant["id"] }), edit: grant["id"])
      end
    end
  end

  def aliases = (@aliases ||= OpnsenseAlias.present.index_by(&:name))

  def service(ports) = SERVICES[ports.to_s] || "port #{ports}"

  # A row, its actions left out where they can't be used: a Removing row, or the VM's access can't change now.
  def rule(key:, ports:, service:, kind:, label:, detail:, note:, status:, file:, vm:, remove:, edit:, warning: nil)
    usable = status != :removing && actionable?(vm)
    Rule.new(key:, ports:, service:, kind:, label:, detail:, note:, status:, change: status == :active ? nil : file.change, vm:,
             warning: warning && (usable || warning.fix.nil?) ? warning : warning&.with(fix: nil, fix_label: nil),
             edit: usable && edit ? edit : nil, remove: usable ? remove : nil)
  end

  def rule_builtins(builtins, side)
    builtins.each_with_index.map do |b, i|
      Rule.new(key: "built-#{side}-#{i}", ports: b.ports, service: b.service, kind: b.kind, label: b.label, detail: b.detail, note: b.note, status: :builtin,
               change: nil, warning: nil, edit: nil, remove: nil, vm: nil)
    end
  end
end

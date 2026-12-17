# Moves a tenant's VMs' own access files (ACCESS-POLICIES, access_<vm>.tf) into the tenant's one file (ACCESS-PORTS,
# access_tenant_<name>.tf): one change per tenant (kind access_migrate), the owner approving it like any change.
#
#   1. Each VM's exposures become its exposed ports (PortExposure), saved when the change is opened.
#   2. Its grants become the tenant's rules, one per source; each grant a target, keeping its id. Its egress becomes the
#      tenant's outbound rules, each keeping its id. Each VM file keeps all it declared (every port alias, its host
#      alias) until the file's next write, which drops what no rule targets.
#   3. The change writes the tenant's file with moved blocks from the old module's addresses to the new ones, and deletes
#      the VMs' files. Descriptions name the tenant now, so the plan updates them in place: it must move and update
#      only, with no create or destroy of any filter, NAT rule or alias (Runs::ChangeRequestWork#refuse_migration_plan!).
#
# Grants on another tenant's VMs whose source is this tenant migrate with that tenant. Legacy VMs' files stay as they
# are. state, moved and files are what it would propose now, also read by the tenant's Access tab before it's opened.
class AccessMigration
  include ActiveModel::Model

  OLD = "module.access_%s".freeze
  # Each object of an old module (modules/access) and where it goes in modules/tenant_access: [resource, key] by the
  # old resource, for grants by their kind.
  GRANTS = {
    "instance" => [ [ "opnsense_firewall_alias.sources", "opnsense_firewall_alias.sources" ], [ "opnsense_firewall_filter.instance_grants", "opnsense_firewall_filter.targets" ] ],
    "network" => [ [ "opnsense_firewall_filter.network_grants", "opnsense_firewall_filter.targets" ] ],
    "tenant" => [ [ "opnsense_firewall_filter.tenant_grants", "opnsense_firewall_filter.targets" ] ],
    "internet" => [ [ "opnsense_firewall_nat_port_forward.internet_grants", "opnsense_firewall_nat_port_forward.internet" ], [ "opnsense_firewall_filter.internet_grants", "opnsense_firewall_filter.internet" ] ]
  }.freeze

  attr_reader :tenant

  validate :migratable

  def initialize(tenant:)
    @tenant = tenant
    super()
  end

  def vms = (@vms ||= Tenant.placed_among(Instance.current.where(tenant: tenant.placement_keys).order(:name)))

  # Each of its VMs with its own access file on main: [[vm, state]].
  def files = (@files ||= vms.filter_map { |vm| (state = ChangeRequest.access_state(vm)) && [ vm, state ] })

  def refusal
    return "#{tenant.name} is a legacy tenant: its instances' access files stay as they are." if tenant.legacy?
    return "Tenant #{tenant.name} isn't ready yet." unless tenant.ready?
    if (open = vms.filter_map { ChangeRequest.pending_access(_1) }.first)
      return "Change ##{open.id} for #{open.instance_name}'s access is still open: finish it first."
    end
    return "No instance in #{tenant.name} has an access file of its own: nothing to move." if files.empty?
    return "Change ##{pending.id} for #{tenant.name}'s rules is still open: finish it first." if pending
    return "Tenant #{tenant.name}'s rules are in its own file already." if ChangeRequest.tenant_access_state(tenant.key)
    return conflicts.first if conflicts.any?
    return stray_refusal if stray.any?

    ChangeRequest.hold_refusal([ Tenants::Roots::NETWORK ])
  end

  def pending = (defined?(@pending) ? @pending : (@pending = ChangeRequest.pending_tenant_access(tenant.key)))

  # The tenant's file as the migration writes it.
  def state = (@state ||= self.class.convert(tenant.key, files.map { |vm, s| [ vm.name, s ] }).merge("moved" => moved))

  # VMs' own files ([[name, state]]) as one tenant's: every port they declare, their grants as rules (rules), their
  # egress. Also how a legacy tenant's Access tab reads its VMs' files, read-only.
  def self.convert(key, files)
    vms = files.to_h do |name, s|
      [ name, { "host" => s["host"], "ports" => s["exposures"].to_h.transform_values { { "ports" => Array(_1["ports"]), "protocol" => _1["protocol"] } } } ]
    end
    { "tenant" => key, "vms" => vms, "rules" => rules(files), "egress" => files.flat_map { |_, s| s["egress"].to_a }.uniq { _1["id"] }.map { |e| e["reason"].present? ? e.merge("reason" => Generated::TenantAccessFile.note(e["reason"])) : e } }
  end

  # The grants of every file, one rule per source, each grant a target keeping its id. A rule's note is its grants', its
  # id its first grant's.
  def self.rules(files)
    grants = files.flat_map { |name, s| s["grants"].to_a.map { [ name, _1 ] } }
    grants.group_by { |_, g| [ g["from"], g["from"] == "internet" ? nil : g["source"] ] }.map do |(from, source), held|
      first = held.first.last
      rule = { "id" => "r#{first['id'].to_s[1..]}", "from" => from } # its first grant's hex, so a rule reads the same each time
      rule["source"] = source if source
      rule.merge!(first.slice("source_host", "source_network")) if from == "instance"
      reason = Generated::TenantAccessFile.note(held.filter_map { |_, g| Generated::TenantAccessFile.note(g["reason"]).presence }.uniq.join("; "))
      rule["reason"] = reason if reason.present?
      rule.merge("targets" => held.map { |vm, g| { "id" => g["id"], "vm" => vm, "port" => g["exposure"], "wan_port" => g["wan_port"] }.compact })
    end
  end

  # Every object of every old file, from its address there to its address in the tenant's module.
  def moved
    to = "module.#{Generated::TenantAccessFile.module_name(tenant.key)}"
    files.flat_map do |vm, s|
      from = format(OLD, vm.name)
      [ [ "#{from}.opnsense_firewall_alias.host", "#{to}.opnsense_firewall_alias.hosts[#{vm.name.to_json}]" ],
        *s["exposures"].to_h.keys.map { [ "#{from}.opnsense_firewall_alias.ports[#{_1.to_json}]", "#{to}.opnsense_firewall_alias.ports[#{"#{vm.name}/#{_1}".to_json}]" ] },
        *s["grants"].to_a.flat_map { |g| GRANTS.fetch(g["from"]).map { |old, new| [ "#{from}.#{old}[#{g['id'].to_json}]", "#{to}.#{new}[#{g['id'].to_json}]" ] } },
        *s["egress"].to_a.map { [ "#{from}.opnsense_firewall_filter.egress[#{_1['id'].to_json}]", "#{to}.opnsense_firewall_filter.egress[#{_1['id'].to_json}]" ] } ]
    end.map { |from, new| { "from" => from, "to" => new } }
  end

  # VMs' own files main has that name this tenant but whose VM isn't one of its VMs (retired, or moved since): their
  # egress is the tenant's too, so the migration would leave it behind. Refused; the file goes first.
  def stray
    @stray ||= begin
      names = files.map { _1.first.name }
      ChangeRequest.access_states_on_main.filter_map { |name, s| name if s["tenant"] == tenant.key && !names.include?(name) }.sort
    end
  end

  def stray_refusal
    "#{stray.to_sentence} #{stray.one? ? 'has an access file' : 'have access files'} naming tenant #{tenant.name} on main, but #{stray.one? ? "isn't one of its instances" : "aren't its instances"}: " \
      "remove #{stray.one? ? 'that file' : 'those files'} first, so no rule is left behind."
  end

  # Exposures the console already has under a file's name with other ports: the file's must win, or a rule would
  # change, so the owner removes the console's first.
  def conflicts
    @conflicts ||= sources_disagree + files.flat_map do |vm, s|
      s["exposures"].to_h.filter_map do |name, spec|
        held = vm.port_exposures.find_by(name:)
        next if held.nil? || held.spec == { "ports" => Array(spec["ports"]), "protocol" => spec["protocol"] }

        "#{vm.name} exposes #{name} as #{held.label} here, but its access file has #{Array(spec['ports']).join(', ').tr(':', '-')}/#{spec['protocol'].downcase}: remove it from #{vm.name}'s page first."
      end
    end
  end

  # Grants from one legacy VM, grouped into one rule, must name it the same way: else the rule would pick one.
  def sources_disagree
    grants = files.flat_map { |_, s| s["grants"].to_a.select { _1["from"] == "instance" } }
    grants.group_by { _1["source"] }.filter_map do |source, held|
      next if held.map { _1.values_at("source_host", "source_network") }.uniq.one?

      "The grants from #{source} name it differently (#{held.map { "#{_1['source_host']} on #{_1['source_network']}" }.uniq.join(', ')}): make them the same first."
    end
  end

  def file = Generated::TenantAccessFile.new(tenant: tenant.key, state:, posture: tenant.posture)

  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      written = file
      files.each do |vm, s|
        s["exposures"].to_h.each do |name, spec|
          next if vm.port_exposures.exists?(name:)

          exposure = vm.port_exposures.create!(name:, ports: Array(spec["ports"]), protocol: spec["protocol"])
          Audit.record(actor:, action: Audit::Actions::EXPOSURE_ADDED, target: exposure, changes: { "name" => name, "ports" => exposure.label, "from" => Generated::AccessFile.path_for(vm.name) })
        end
      end
      ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "access_migrate", title: "Move #{tenant.name}'s rules into its own access file", actor:,
                             files: [ { "tenant_access" => { "tenant" => tenant.key, "state" => written.state } }, *files.map { |vm, _| { "delete" => Generated::AccessFile.path_for(vm.name) } } ],
                             audit: { "tenant" => tenant.key, "moved" => written.state["moved"].size })
    end
  end

  def conflict_message = "Another change for #{tenant.name}'s rules was opened just now: open it from Activity, or try again."

  private

  def reset_checks
    %i[@vms @files @pending @state @conflicts @stray].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
  end

  def migratable
    reason = refusal
    return errors.add(:base, reason) if reason

    file
  rescue ArgumentError => e
    errors.add(:base, "The files can't be merged: #{e.message}.")
  end
end

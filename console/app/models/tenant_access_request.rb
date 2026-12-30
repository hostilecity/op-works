# Change a tenant's rules (ACCESS-PORTS, FR-6.3, FR-6.5; mockups access-v4-tenant.html, access-v4-add-inbound.html,
# access-v4-edit-rule.html): one operation on its generated access file (Generated::TenantAccessFile), proposed as a
# change of the network project, or added to the open one until it is approved (ACCESS-V3's join; owner, 2026-12-23: while
# it is being prepared too), planned and applied after approval. A file with nothing left in it is deleted.
#
#   add_rule     a source (tenant:<name>, network:<legacy /24> or network:vpn, instance:<VM on a legacy /24>, internet:) and its
#                targets, each "<vm>/<port>", an exposed port of one of the tenant's VMs; an internet target takes its own
#                WAN port (wan_ports). One rule per source (owner, 2026-12-16): a source that has one is edited instead.
#   edit_rule    a rule's targets and note; unticking every target removes the rule (owner, 2026-12-16).
#   remove_rule  a rule.
#   allow_from   another tenant's outbound rule to one of this tenant's VM ports (source_tenant, target): its rule here
#                takes the target, or a new one is made.
#   note         a rule's or an outbound rule's note.
#   egress       (from the rail given, of a tenant with several) an outbound rule to each of the aliases (made in OPNsense by the owner), on one port, for every VM of the
#                tenant. All or none. A rule's note is its alias's description (owner, 2026-12-23).
#   unegress     removes one.
#
# Rules target explicit VM ports only (owner, 2026-12-16): exposing a port never adds it to a rule (ExposeRequest), and
# only a targeted port is in the file, its ports copied in. Each write drops the ports no rule targets any more and a
# migration's moved blocks (AccessMigration). Legacy tenants are read-only, and a tenant whose VMs still have their own
# access files moves them into its own first (AccessMigration).
class TenantAccessRequest
  include ActiveModel::Model

  OPERATIONS = %w[add_rule edit_rule remove_rule allow_from note egress unegress].freeze
  # A file's state on main, as its open change would leave it (nil: deleted), and that change.
  Held = Data.define(:main, :after, :change)

  attr_reader :tenant, :operation, :params

  validate :changeable
  validate :operation_known, if: -> { errors.none? }
  validate :fits, if: -> { errors.none? }

  def initialize(tenant:, operation: nil, params: {})
    @tenant = tenant
    @operation = operation.to_s
    @params = params.to_h.deep_stringify_keys
  end

  def self.held(key)
    main = ChangeRequest.tenant_access_state(key)
    change = ChangeRequest.pending_tenant_access(key) || ChangeRequest.unprepared_tenant_access(key)
    Held.new(main:, after: change ? change.tenant_access_for(key) : main, change:)
  end

  # Every rule of a tenant's file that targets a VM's port, on main or in its open change, each once: [rule].
  def self.rules_using(key, vm, port)
    held = held(key)
    [ held.after, held.main ].compact.flat_map { _1["rules"] }.uniq { _1["id"] }.select { |rule| rule["targets"].any? { _1["vm"] == vm && _1["port"] == port } }
  end

  # The words a rule's source shows as: lb, tenant fleet, the legacy public /24, the internet.
  def self.source_label(rule)
    case rule["from"]
    when "tenant" then "tenant #{TenantRail.label(rule['source'])}"
    when "network" then VpnNetwork.source?(rule) ? VpnNetwork::LABEL : "the legacy #{rule['source']} /24"
    when "internet" then "the internet"
    else rule["source"].to_s
    end
  end

  def held = (@held ||= self.class.held(tenant.key))

  def pending_change = held.change

  def joining? = pending_change&.kind == "access" && ChangeRequest.joinable?(pending_change)

  # What the operation applies to: the joined change's file, or main's, or a fresh one.
  def base
    return @base if defined?(@base)

    @base = (joining? ? pending_change.tenant_access_for(tenant.key) : held.main) || { "tenant" => tenant.key, "vms" => {}, "rules" => [], "egress" => [] }
  end

  # The tenant's VMs as main has them.
  def vms = (@vms ||= Tenant.placed_among(Instance.current.where(tenant: tenant.placement_keys).order(:name)))

  # Its VMs whose own access file is still on main or open (ACCESS-POLICIES): their rules move first (AccessMigration).
  def unmigrated
    @unmigrated ||= begin
      names = vms.map(&:name)
      open = ChangeRequest.vm_access.pending.where(target_path: names.map { Generated::AccessFile.path_for(_1) }).map(&:instance_name)
      names & (ChangeRequest.access_states_on_main.keys | open)
    end
  end

  # Why its rules can't be changed here at all, or nil.
  def refusal
    return "#{tenant.name} is a legacy tenant: read-only." if tenant.legacy?
    return "Tenant #{tenant.name} isn't ready yet: change its rules once it is." unless tenant.ready?
    return pending_refusal if pending_change && !joining?
    if unmigrated.any?
      return "#{unmigrated.to_sentence} still #{unmigrated.one? ? 'has its' : 'have their'} own access #{unmigrated.one? ? 'file' : 'files'}: " \
             "move #{unmigrated.one? ? 'its' : 'their'} rules into tenant #{tenant.name}'s first."
    end

    ChangeRequest.hold_refusal([ Tenants::Roots::NETWORK ])
  end

  def pending_refusal
    return "Change ##{pending_change.id} moves #{tenant.name}'s rules into its own file: change them once it's applied." if pending_change.kind == "access_migrate"

    return "Change ##{pending_change.id} #{pending_change.exposure["operation"] == "expose" ? "exposes" : "closes"} a port on #{pending_change.exposure["vm"]}: change #{tenant.name}'s rules once it's applied." if pending_change.exposure

    return "Change ##{pending_change.id} renames #{pending_change.renamed_from}, which #{tenant.name}'s rules name: change them once it's applied." if pending_change.kind == "rename"

    case pending_change.state
    when "proposing" then "Change ##{pending_change.id} for #{tenant.name}'s rules is being planned: add to it once its plan waits for approval." # one from before 2026-12-23
    when "applying" then "Change ##{pending_change.id} for #{tenant.name}'s rules is being applied: change them again once it's done."
    else "Change ##{pending_change.id} for #{tenant.name}'s rules is still open."
    end
  end

  # The file the operation leaves (after a valid check).
  attr_reader :file

  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      files = @file.empty? ? [ { "delete" => @file.path } ] : [ { "tenant_access" => { "tenant" => tenant.key, "state" => @file.state } } ]
      next join!(files, actor) if joining?

      ChangeRequest.propose!(root: Tenants::Roots::NETWORK, title: title.first(120), kind: "access", files:, actor:, joined_from: { "operations" => [ title.first(120) ] },
                              audit: { "operation" => operation, "tenant" => tenant.key })
    end
  end

  # Its file with more rules, for a change that isn't only of its rules (SERVICE-REACH): egress, outbound rules by alias, port
  # and protocol; targets, its instances' ports that another tenant is to reach; openings, those that a rail of its own is to
  # (RailOpenings#opening). exposing: ports that the change exposes with them, { [instance, name] => ports and protocol }. All or none: ArgumentError with why not.
  # Nothing else in the file is touched, so its plan adds these alone. Returns the change's file entry, and the new rules'
  # ids as given: [[an outbound rule, a target or an opening, its id]].
  Added = Data.define(:file, :ids)

  def adding(egress: [], targets: [], openings: [], exposing: {})
    @exposing = exposing
    why = refusal || (pending_change && pending_refusal)
    raise ArgumentError, why.delete_suffix(".") if why

    state = base.deep_dup.except("moved")
    egress.group_by { _1.values_at("ports", "protocol", "rail") }.each do |(ports, protocol, rail), rules|
      with("aliases" => rules.map { _1["alias"] }, "ports" => ports, "protocol" => protocol, "rail" => rail) { state = after_egress(state) }
    end
    targets.each { |target| with("source_tenant" => target["from"], "target" => "#{target['vm']}/#{target['port']}") { state = after_allow_from(state) } }
    openings.each { |one| state["openings"] = state["openings"].to_a + [ { "id" => Generated::TenantAccessFile.new_id("o"), **one.slice("from", "vm", "port") } ] }
    state["vms"] = declared(state).deep_merge(state["vms"]) # what is in the file stays as it is there
    checked = Generated::TenantAccessFile.new(tenant: tenant.key, state:, posture: tenant.posture)
    ids = egress.map { |rule| [ rule, state["egress"].reverse.find { _1.slice("alias", "ports", "protocol") == rule.slice("alias", "ports", "protocol") }["id"] ] }
    ids += targets.map { |target| [ target, target_id(state, target) ] }
    ids += openings.map { |one| [ one, state["openings"].reverse.find { _1.slice("from", "vm", "port") == one.slice("from", "vm", "port") }["id"] ] }
    Added.new(file: { "tenant_access" => { "tenant" => tenant.key, "state" => checked.state } }, ids:)
  end

  # Its file with these openings (RailOpenings#opening), for a change that lists them. Nothing else in it is touched. The file's
  # entry for the change, or ArgumentError with why it can't be written now.
  # onto: the file as the same change has it already.
  def opening(asked, onto: nil)
    why = own_rules_refusal and raise ArgumentError, why.delete_suffix(".")

    state = (onto || base).deep_dup.except("moved")
    asked.each do |one|
      state["vms"] = state["vms"].deep_merge(one["vm"] => { "host" => one["host"], "rail" => one["rail"], "ports" => { one["port"] => one.slice("ports", "protocol") } })
      state["openings"] = state["openings"].to_a + [ { "id" => Generated::TenantAccessFile.new_id("o"), **one.slice("from", "vm", "port") } ]
    end
    entry_of(state)
  end

  # The same without these, by id: a port nothing else uses goes with them.
  def closing(ids)
    why = own_rules_refusal and raise ArgumentError, why.delete_suffix(".")

    state = base.deep_dup.except("moved")
    state["openings"] = state["openings"].to_a.reject { ids.include?(_1["id"]) }
    state["vms"] = declared(state)
    entry_of(state)
  end

  # The same without what is from a rail: its own outbound rules, and what it reaches behind it. nil when there is none.
  def without_rail(rail)
    named = rail.key if rail.long_key?
    state = base.deep_dup.except("moved")
    left = { "egress" => state["egress"].reject { _1["rail"] == named }, "openings" => state["openings"].to_a.reject { _1["from"] == rail.key } }
    return if left == { "egress" => state["egress"], "openings" => state["openings"].to_a }

    state.merge!(left)
    state["vms"] = declared(state)
    entry_of(state)
  end

  # Why its file can't be written beside its open change, or at all.
  def own_rules_refusal = pending_change ? pending_refusal : refusal

  def conflict_message = "Another change for #{tenant.name}'s rules was opened just now: open it from Activity, or try again."

  private

  def entry_of(state)
    file = Generated::TenantAccessFile.new(tenant: tenant.key, state:, posture: tenant.posture)
    file.empty? ? { "delete" => file.path } : { "tenant_access" => { "tenant" => tenant.key, "state" => file.state } }
  end

  def with(params)
    @params, @aliases = params, nil
    yield
  end

  def target_id(state, target)
    rule = state["rules"].find { _1["from"] == "tenant" && _1["source"] == target["from"] }
    rule["targets"].find { _1.values_at("vm", "port") == target.values_at("vm", "port") }["id"]
  end

  # The open change takes the new file at once, and waits for no plan without it: its run writes what the change holds
  # when it gets to it, and looks again, under this row's lock, before it puts a plan up for approval
  # (Runs::ProposeJob#prepare_rules). So only a change with no such run starts one, however many rules join meanwhile.
  def join!(files, actor)
    change = pending_change
    change.lock!
    unless ChangeRequest.joinable?(change)
      errors.add(:base, "Change ##{change.id} moved on just now: try again.")
      raise ActiveRecord::Rollback
    end

    joined = "#{change.title}; #{title.downcase_first}"
    preparing = change.proposing?
    waiting = change.joined_from.to_h
    change.update!(files:, title: joined.length <= 120 ? joined : "Change tenant #{tenant.name}'s rules", state: "proposing", failure: nil,
                   head_sha: change.replan_head_sha || change.head_sha, replan_head_sha: nil, # the head as it was pushed
                   joined_from: waiting.merge("operations" => waiting["operations"].to_a + [ title.first(120) ]))
    Runs.start!(job_type: "propose", parameters: { root: Tenants::Roots::NETWORK, change_request: change.id }, actor:) unless preparing
    Audit.record(actor:, action: Audit::Actions::CHANGE_JOINED, target: change, changes: { "files" => change.paths, "operation" => operation })
    change
  end

  def reset_checks
    %i[@held @base @vms @unmigrated @used_wan_ports].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
  end

  def title
    rule = base["rules"].find { _1["id"] == params["id"].to_s }
    case operation
    when "add_rule" then "Allow #{source_words} into #{tenant.name}"
    when "edit_rule" then params["targets"].blank? ? "Remove #{rule_words(rule)} in #{tenant.name}" : "Edit #{rule_words(rule)} in #{tenant.name}"
    when "remove_rule" then "Remove #{rule_words(rule)} in #{tenant.name}"
    when "allow_from" then "Allow tenant #{TenantRail.label(params['source_tenant'])} to #{params['target'].to_s.tr('/', ' ')} in #{tenant.name}"
    when "note" then "Edit a note in #{tenant.name}'s rules"
    when "egress" then "Allow #{tenant.name} out to #{alias_words}"
    else "Stop #{tenant.name}'s outbound rule to an alias"
    end
  end

  def rule_words(rule) = rule ? "#{self.class.source_label(rule)}'s rule" : "a rule"

  def source_words
    kind, name = params["source"].to_s.split(":", 2)
    self.class.source_label("from" => kind, "source" => name)
  end

  def changeable
    reason = refusal
    errors.add(:base, reason) if reason
  end

  def operation_known
    errors.add(:base, "Choose what to change.") unless OPERATIONS.include?(operation)
  end

  def fits
    state = send(:"after_#{operation}", base.deep_dup.except("moved"))
    state["vms"] = declared(state)
    @file = Generated::TenantAccessFile.new(tenant: tenant.key, state:, posture: tenant.posture)
    errors.add(:base, "That changes nothing.") if @file.state == Generated::TenantAccessFile.new(tenant: tenant.key, state: base, posture: tenant.posture).state
  rescue ArgumentError => e
    errors.add(:base, e.message.upcase_first)
  end

  def after_add_rule(state)
    rule = source_rule(params["source"].to_s)
    if (held = state["rules"].find { _1.values_at("from", "source") == rule.values_at("from", "source") })
      raise ArgumentError, "#{self.class.source_label(held)} has a rule already: edit it"
    end

    rule["targets"] = picked_targets(rule, [])
    raise ArgumentError, "choose at least one target" if rule["targets"].empty?

    rule["reason"] = Generated::TenantAccessFile.note(params["reason"])
    state["rules"] << rule
    state
  end

  def after_edit_rule(state)
    rule = find_rule(state)
    rule["targets"] = picked_targets(rule, rule["targets"])
    return after_remove_rule(state) if rule["targets"].empty? # unticking every target removes the rule

    rule["reason"] = Generated::TenantAccessFile.note(params["reason"]) if params.key?("reason")
    state
  end

  def after_remove_rule(state)
    rule = find_rule(state)
    state["rules"].delete_if { _1["id"] == rule["id"] }
    state
  end

  def after_allow_from(state)
    raise ArgumentError, "choose an instance's exposed port" if params["target"].blank?

    asked = source_rule("tenant:#{params['source_tenant']}")
    rule = state["rules"].find { _1["from"] == "tenant" && _1["source"] == asked["source"] }
    unless rule
      rule = asked.merge("targets" => [], "reason" => Generated::TenantAccessFile.note(params["reason"]))
      state["rules"] << rule
    end
    key = params["target"].to_s
    raise ArgumentError, "#{self.class.source_label(rule)} reaches #{key.tr('/', ' ')} already" if rule["targets"].any? { "#{_1['vm']}/#{_1['port']}" == key }

    rule["targets"] = picked_targets(rule, rule["targets"], keys: rule["targets"].map { "#{_1['vm']}/#{_1['port']}" } + [ key ])
    state
  end

  def after_note(state)
    rule = (state["rules"] + state["egress"]).find { _1["id"] == params["id"].to_s } or raise ArgumentError, "that rule isn't there any more"
    rule["reason"] = Generated::TenantAccessFile.note(params["reason"])
    state
  end

  def after_egress(state)
    raise ArgumentError, "choose at least one alias" if aliases.empty?

    # Only aliases the owner made in OPNsense, as the latest sync found them (FR-6.5).
    found = OpnsenseAlias.present.where(name: aliases).index_by(&:name)
    ports, protocol = params["ports"].to_s.strip.tr("-", ":"), params["protocol"].to_s
    raise ArgumentError, "the port must be a port or a range" unless Generated::TenantAccessFile.port?(ports)

    rail = tenant.several_rails? ? tenant.ready_rails.find { _1.posture == params["rail"].to_s } || raise(ArgumentError, "choose which rail it is from") : tenant.rail
    on = rail.long_key? ? { "rail" => rail.key } : {}
    reached = state["egress"].filter_map { _1["alias"] if _1.values_at("ports", "protocol", "rail") == [ ports, protocol, on["rail"] ] }
    refused = aliases.filter_map do |name|
      if !found.key?(name) then "#{name} isn't an alias OPNsense listed at the last sync: make it in OPNsense, then Sync now"
      elsif reached.include?(name) then "tenant #{tenant.name} already reaches #{name} on #{ports.tr(':', '-')}/#{protocol.downcase}"
      end
    end
    raise ArgumentError, refused.join("; ") if refused.any?

    aliases.each { |name| state["egress"] << { "id" => Generated::TenantAccessFile.new_id("e"), "alias" => name, "ports" => ports, "protocol" => protocol, "reason" => found[name].note.to_s, **on } }
    state
  end

  def aliases = (@aliases ||= Array(params["aliases"]).map(&:to_s).compact_blank.uniq)

  # Their names, or the first and how many more where a title has no room for them.
  def alias_words
    names = aliases.to_sentence
    names.length <= 60 ? names : "#{aliases.first} and #{aliases.size - 1} more aliases"
  end

  def after_unegress(state)
    raise ArgumentError, "that outbound rule isn't there any more" unless state["egress"].reject! { _1["id"] == params["id"].to_s }

    state
  end

  def find_rule(state) = state["rules"].find { _1["id"] == params["id"].to_s } || raise(ArgumentError, "that rule isn't there any more")

  # A new rule's source, checked against the tenant's posture (AccessPosture, ADR 0024) and refused when it's the tenant
  # itself (its VMs reach each other already).
  def source_rule(value)
    kind, name = value.split(":", 2)
    rule = { "id" => Generated::TenantAccessFile.new_id("r"), "from" => kind }
    source_tenant = nil # one of its rails, since a rule sits on one interface (ADR 0026)
    case kind
    when "tenant"
      source_tenant = TenantRail.by_key(name.to_s) || Tenant.current.networked.find_by(key: name.to_s)&.then { _1.rail unless _1.several_rails? }
      raise ArgumentError, "#{name.presence || 'that'} isn't a ready tenant" unless source_tenant&.ready?

      rule["source"] = source_tenant.key
    when "network"
      if name == VpnNetwork::KEY
        raise ArgumentError, "the VPN's interface isn't set yet" unless VpnNetwork.offered?
      else
        raise ArgumentError, "#{name.presence || 'that'} isn't a legacy /24" unless Generated::InstanceFile.networks.key?(name.to_s)
      end

      rule["source"] = name
    when "instance"
      vm = Instance.current.where.not(dns_name: [ nil, "" ]).find_by(name: name.to_s)
      raise ArgumentError, "#{name.presence || 'that'} isn't an instance a rule can come from" unless vm
      raise ArgumentError, "#{vm.name} is in a tenant: pick its tenant, since OPNsense can't tell one instance in a tenant from another" if Tenant.placed?(vm)

      network = MoveRequest.network_of(vm)
      raise ArgumentError, "the console doesn't know which legacy /24 #{vm.name} is on" unless Generated::InstanceFile.networks.key?(network.to_s)

      rule.merge!("source" => vm.name, "source_host" => vm.dns_name, "source_network" => network)
    when "internet" then nil
    else raise ArgumentError, "choose a source"
    end
    refused = AccessPosture.refusal(tenant, kind, source_tenant:, source: name)
    raise ArgumentError, refused.delete_suffix(".") if refused

    rule
  end

  # The targets picked (params targets, or keys), keeping each one the rule had by its id and WAN port, unless a new WAN
  # port is given; a new one gets a new id. Each must be a port one of the tenant's VMs exposes.
  def picked_targets(rule, had, keys: Array(params["targets"]).map(&:to_s).uniq)
    wan_ports = params["wan_ports"].is_a?(Hash) ? params["wan_ports"] : {}
    keys.map do |key|
      vm, port = key.split("/", 2)
      target = had.find { _1["vm"] == vm && _1["port"] == port }&.dup || { "id" => Generated::TenantAccessFile.new_id("t"), "vm" => vm, "port" => port }
      exposed!(vm, port, rule) unless had.any? { _1["vm"] == vm && _1["port"] == port }
      if rule["from"] == "internet"
        given = wan_ports[key].to_s.strip
        target["wan_port"] = Integer(given, 10, exception: false) || raise(ArgumentError, "give #{vm}'s #{port} a WAN port") if given.present? || target["wan_port"].nil?
        if (holder = used_wan_ports[target["wan_port"]])
          raise ArgumentError, "WAN port #{target['wan_port']} is forwarded already (#{holder}): two forwards of one port conflict"
        end
      end
      target
    end
  end

  # A new target must be a current VM of the tenant, with a DNS record, exposing that port.
  def exposed!(vm_name, port, rule)
    vm = vms.find { _1.name == vm_name } or raise ArgumentError, "#{vm_name.presence || 'that instance'} isn't an instance in tenant #{tenant.name}"
    raise ArgumentError, "#{vm.name} has no DNS record yet: add rules to it once main is applied" if vm.dns_name.blank? || !vm.in_state
    raise ArgumentError, "#{vm.name} doesn't expose #{port.presence || 'that port'}: expose it on its page first" unless vm.port_exposures.exists?(name: port.to_s) || @exposing.to_h.key?([ vm.name, port.to_s ])
    return unless tenant.several_rails?

    rail = tenant.rail_of(vm) or raise ArgumentError, "the console doesn't know yet which rail #{vm.name} is on: refresh it first"
    refused = AccessPosture.new(tenant:, rail:).source_refusal(rule["from"], source_tenant: (TenantRail.by_key(rule["source"]) if rule["from"] == "tenant"), source: rule["source"])
    raise ArgumentError, "instance #{vm.name} is on the #{rail.posture} rail. #{refused.delete_suffix(".")}" if refused
  end

  # WAN ports forwarded by any access file on main or in an open change, but this tenant's own internet rules: { port =>
  # what holds it }. This file's own targets are checked by Generated::TenantAccessFile.
  def used_wan_ports
    @used_wan_ports ||= begin
      used = {}
      ChangeRequest.access_states.each do |name, states|
        states.each { |s| s["grants"].to_a.each { used[_1["wan_port"]] = "#{name}'s access file" if _1["from"] == "internet" } }
      end
      ChangeRequest.tenant_access_states.each do |key, states|
        next if key == tenant.key

        states.each { |s| s["rules"].select { _1["from"] == "internet" }.each { |r| r["targets"].each { used[_1["wan_port"]] = "tenant #{key}'s rules" } } }
      end
      used
    end
  end

  # The VMs and ports the rules and openings are to, as the file declares them: each VM's DNS name and each port's ports and protocol,
  # as the console has them now, or as the file had them for one it no longer finds.
  def declared(state)
    (state["rules"].flat_map { _1["targets"] } + state["openings"].to_a).group_by { _1["vm"] }.sort.to_h do |name, targets|
      vm = vms.find { _1.name == name }
      had = base.dig("vms", name) || {}
      ports = targets.map { _1["port"] }.uniq.sort.to_h do |port|
        [ port, vm&.port_exposures&.find_by(name: port)&.spec || @exposing.to_h[[ name, port ]] || had.dig("ports", port) || raise(ArgumentError, "#{name} doesn't expose #{port}") ]
      end
      [ name, { "host" => vm&.dns_name.presence || had["host"], "ports" => ports, "rail" => vm ? tenant.rail_of(vm)&.key : had["rail"] } ]
    end
  end
end

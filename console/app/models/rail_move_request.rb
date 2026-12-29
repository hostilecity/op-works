# Move an instance to another rail of its tenant (RAILS-MOVE, ADR 0026 section 9; mockups rails-move.html, rails-move-approve.html):
# offered on its Settings while the tenant has several. One change (kind rail_move): its card, a restart, its address and DNS record,
# with what no longer holds closed first and what is new opened last (Runs::RailMoveWork). It keeps its disks, services, backups, name
# and MAC address.
class RailMoveRequest
  include ActiveModel::Model
  include BlocksSetting

  # How long the rail it left takes nothing new, and what lets others in to it waits: OPNsense follows a name to its new address within
  # this, by the record's life and how often it looks.
  SETTLES = 10.minutes

  # What a record may live for that: OPNsense looks again every 5 minutes, and may have been told the old address just before.
  RECORD_LIFE = 5.minutes

  Target = Data.define(:rail, :left, :reason) do
    def words = "#{rail.label}, #{reason || "#{left} #{'place'.pluralize(left)} left"}"
  end

  attr_reader :instance

  validate :movable

  # change: the move itself, when it is looked at again.
  def initialize(instance:, rail: nil, change: nil)
    @instance = instance
    @posture = rail.presence&.to_s
    @change = change
    super()
  end

  def tenant = (defined?(@tenant) ? @tenant : (@tenant = Tenant.placed?(instance) ? Tenant.by_key(instance.tenant)&.then { _1 unless _1.legacy? } : nil))

  def offered? = tenant&.several_rails? || false

  # The rail it is on.
  def from = tenant&.rail_of(instance)

  # The one picked, or the first that can take it.
  def to = (@to ||= (@posture ? rails.find { _1.posture == @posture } : targets.find { _1.reason.nil? }&.rail))

  def targets = @targets ||= rails.map { |rail| Target.new(rail:, left: left_on(rail), reason: reason_of(rail)) }

  # Why it can't move at all, or nil.
  def blocked
    name = instance.name
    return block("#{name} runs the console's worker, which a move would cut off.", "Runs this console", lasting: true) if MoveRequest.console_vm?(instance)
    return block_absent("#{name} isn't created yet: it moves once main is applied.", "moved") unless instance.in_state && instance.instance_file
    return blocked_by_backup if blocked_by_backup
    return block("#{name} is powered off: start it first, since the move waits for its new address.", "Powered off: start it first") unless instance.running?
    return block("#{instance.instance_file} is hand-written: convert it to the generated form first.", "Managed by hand: can't be moved here", lasting: true) unless values
    return block("The console doesn't know yet which rail #{name} is on: refresh it first.", "Refresh first: its rail isn't read yet") unless from

    blocked_by_tidy || blocked_by_unfinished_move || blocked_by_data_move || blocked_by_open || blocked_by_internet
  end

  # As blocked, with no rail to go to.
  def card_blocked = blocked || (block(nil, "No rail can take it now") if targets.all?(&:reason))

  # Why the rail picked can't take it, or nil.
  def rail_blocked
    return block("Choose which of #{tenant&.name}'s rails #{instance.name} goes onto.", "Choose a rail") unless to

    why = reason_of(to) and return block("#{tenant.name}'s #{to.posture} rail can't take #{instance.name}: #{why}.", "The #{to.posture} rail can't take it: #{why}")
    refused = AccessPosture.refused(to.posture, rules_to_it) or return
    return if refused.empty?

    named = refused.map { TenantAccessRequest.source_label(_1) }.to_sentence(last_word_connector: " and ")
    block("#{tenant.name}'s #{to.posture} rail takes nothing from #{named}: take #{instance.name} out of #{refused.one? ? 'that rule' : 'those rules'} first.", "Remove [access from #{named}] first", [ :access, tenant.key ])
  end

  def old_address = instance.ipv4

  # What changes, in words. The approval lists the same.
  def closes = effects.fetch("closes")
  def keeps = effects.fetch("keeps")
  def opens = effects.fetch("opens")

  # What its services need from the new rail that this can't let through: [ServiceReach::Row].
  def unreached = reach.open.select { reach.required?(_1) } - reach.adding

  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      ChangeRequest.propose!(root: tenant.key, kind: "rail_move", title: "Move #{instance.name} to the #{to.posture} rail", actor:, files:,
                             rail_move: { "from" => from.posture, "to" => to.posture, "address" => old_address.to_s, **effects, "closing" => closing, "opening" => opening, "between" => between },
                             audit: { "tenant" => tenant.key, "from" => from.posture, "to" => to.posture, "address" => old_address.to_s })
    end
  rescue ArgumentError => e
    errors.add(:base, "#{e.message.upcase_first}.")
    nil
  end

  private

  def rails = tenant ? tenant.all_rails.reject { _1.key == from&.key } : []

  def left_on(rail) = [ Tenants::VM_ADDRESSES - held.fetch(rail.posture, []).size, 0 ].max

  def held = (@held ||= tenant.held_by)

  def reason_of(rail)
    if rail.dropping? then "being dropped"
    elsif !rail.ready? then "not ready"
    elsif rail.held? then "free again at #{rail.held_until.utc.strftime('%H:%M')} UTC"
    elsif left_on(rail).zero? then "full"
    end
  end

  def values = (defined?(@values) ? @values : (@values = ChangeRequest.generated_values(instance)))

  def blocked_by_open
    keys = [ tenant.key, Tenants::Roots::NETWORK ]
    held = blocked_by_hold(keys, except: @change&.id) and return held
    open = ChangeRequest.open_on(keys, except: @change&.id).first or return
    block_open("Change ##{open.id} is open on #{Tenants::Roots.label(keys.find { open.planned_roots.include?(_1) } || keys.first)}: finish it first.", open)
  end

  # It comes in on WAN, so no rail's rules would stop it at a stale address.
  def blocked_by_internet
    block("#{instance.name} has a port open to the internet: close it first.", "Close its port to the [internet] first", [ :access, tenant.key ]) if rules_to_it.any? { _1["from"] == "internet" }
  end

  def state = (@state ||= (ChangeRequest.tenant_access_state(tenant.key) || { "tenant" => tenant.key, "vms" => {}, "rules" => [], "egress" => [] }).deep_dup.except("moved"))

  def openings = Array(state["openings"])

  def rules_to_it = state["rules"].select { |rule| rule["targets"].any? { _1["vm"] == instance.name } }

  # Those of the rail in front of the one it leaves, to it.
  def left_openings = openings.select { _1["vm"] == instance.name }

  # And of the one it goes to.
  def new_openings
    front = RailOpenings.new(tenant).front_of(to) or return []
    @new_openings ||= instance.port_exposures.order(:name).map { |port| { "id" => Generated::TenantAccessFile.new_id("o"), "from" => front.key, "vm" => instance.name, "port" => port.name } }
  end

  def port_of(name) = instance.port_exposures.find_by(name:)&.spec || state.dig("vms", instance.name, "ports", name)

  # As Runs::ReachWork::ReachRule takes an opening.
  def rule_of(opening) = { **opening.slice("id", "from", "vm", "port"), "opening" => true, "tenant" => tenant.key, "to" => instance.name, **port_of(opening["port"]).slice("ports", "protocol") }

  def closing = left_openings.map { rule_of(_1) }

  def opening = new_openings.map { rule_of(_1) } + Array(reach_parts.last.to_h["rules"])

  # What its services need from the new rail, ticked as an install has it: all that they can't do without.
  def reach
    @reach ||= ServiceReach.new(tenant:, rail: to, family: instance.family, catalog: StoredCatalog.catalog, services: InstanceService.for(instance)&.services.to_h)
  end

  def reach_parts = (@reach_parts ||= reach.change_parts)

  # The tenant's rules once what goes is gone, and once it has moved.
  def without
    left = state.deep_dup.merge("openings" => openings - left_openings)
    used = ->(vm, port) { (left["rules"].flat_map { _1["targets"] } + left["openings"]).any? { _1.values_at("vm", "port") == [ vm, port ] } }
    spec = left["vms"][instance.name] or return left
    ports = spec["ports"].select { |port, _| used.(instance.name, port) }
    left["vms"] = ports.any? ? left["vms"].merge(instance.name => spec.merge("ports" => ports)) : left["vms"].except(instance.name)
    left
  end

  def after
    moved = without
    own = reach_parts.first.find { _1.dig("tenant_access", "tenant") == tenant.key }
    moved["egress"] = own.dig("tenant_access", "state", "egress") if own
    moved["openings"] += new_openings
    ports = new_openings.to_h { [ _1["port"], port_of(_1["port"]) ] }
    if ports.any? || moved["vms"].key?(instance.name)
      had = moved["vms"][instance.name].to_h
      moved["vms"][instance.name] = { "host" => instance.dns_name, "ports" => had["ports"].to_h.merge(ports), "rail" => to.key }
    end
    moved
  end

  def file_of(state) = Generated::TenantAccessFile.new(tenant: tenant.key, state:, posture: tenant.posture)

  def files
    file = file_of(after)
    main = ChangeRequest.tenant_access_state(tenant.key)
    own = if file.empty? then ({ "delete" => file.path } if main && !file_of(main).empty?)
    elsif main.nil? || file.content != file_of(main).content then { "tenant_access" => { "tenant" => tenant.key, "state" => file.state } }
    end
    [ { "write" => values.except("rail").merge("network" => Generated::InstanceFile::TENANT, **(to.long_key? ? { "rail" => to.posture } : {})) }, own,
      *reach_parts.first.reject { _1.dig("tenant_access", "tenant") == tenant.key } ].compact
  end

  # Each tenant's rules while it moves: with what goes gone, and nothing new.
  def between
    own = file_of(without)
    { tenant.key => (own.state unless own.empty?), **reach_parts.first.filter_map { _1.dig("tenant_access", "tenant") }.without(tenant.key).to_h { [ _1, ChangeRequest.tenant_access_state(_1) ] } }
  end

  def effects = @effects ||= RailMoveEffects.new(instance:, tenant:, from:, to:, state:, opening: new_openings, reach: reach.adding).to_h

  def movable
    why = blocked || rail_blocked
    errors.add(:base, why.message || "#{why.short.delete('[]')}.") if why
  end

  def reset_checks
    %i[@to @targets @held @values @state @new_openings @reach @reach_parts @effects @tenant].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
    instance.reload
  end
end

# Drop a rail of a tenant (RAILS-ADD-DROP, ADR 0026 section 8; mockup rails-drop.html): ADR 0021's deletion for one rail, in the
# same steps, by what main and OPNsense still have of it:
#   drop:     a change takes its rules, DHCP and alias out, and its own outbound rules and openings with them;
#   unassign: the worker unassigns its interface in OPNsense (Runs::TenantUnassignJob);
#   remove:   a change takes its VLAN device and port group, and its name out of the tenant's root;
# and the row goes, with its VLAN ID and /28 free again.
#
# It is marked (TenantRail#dropping?) with the first step, under the request lock: from then on nothing new goes onto it and no
# rule is made from it. What refuses a drop is looked at again before each of its changes is merged (still_free).
class RailDrop
  include ActiveModel::Model

  # what: what is in the way, for the button's place. change: the change that is, to link to.
  Blocked = Data.define(:what, :change) do
    def initialize(what:, change: nil) = super
  end

  attr_reader :tenant, :rail

  validate :droppable

  def initialize(tenant:, rail:)
    @tenant = tenant
    @rail = rail
    super()
  end

  def self.of(change) = Tenant.by_key(change.tenant_key)&.then { |tenant| tenant.all_rails.find { _1.key == change.tenant_rail }&.then { new(tenant:, rail: _1) } }

  # Why it can't be dropped now, or go on being, or nil.
  def blocked
    return @blocked if defined?(@blocked)

    @blocked = in_use || waits
  end

  # What uses it, or nil. The rest of blocked is about when.
  def in_use
    names = tenant.held_by.fetch(rail.posture, []).sort
    return Blocked.new(what: "Move or retire #{names.size > 3 ? "its #{names.size} instances" : TenantRail.words(names)} first") if names.any?

    maybe = maybe_on_it and return maybe
    return Blocked.new(what: "It's the only rail that's ready") if tenant.ready_rails.none? { _1.key != rail.key }

    from = rules_from_it
    Blocked.new(what: "Remove it from #{from.map { "#{_1}'s" }.to_sentence} rules first") if from.any?
  end

  # Whether its steps go on by themselves, or wait for an approval.
  def under_way? = tenant.unassigning? || rail.drop_change_request&.pending? || false

  # OPNsense refused to unassign it, which the owner makes by hand.
  def by_hand? = rail.dropping? && next_step == :unassign && rail.note.present? && !tenant.unassigning?

  # The hand step that couldn't be checked, for a second confirmation.
  def unchecked? = rail.note.to_s.start_with?(Runs::TenantUnassignJob::UNCHECKED)

  # Nothing of it runs or waits: it is gone on with from here.
  def stopped? = rail.dropping? && !under_way? && next_step != :retry

  def next_step
    return :retry if rail.drop_change_request&.then { _1.failed? && _1.merged? }

    entry = tenant.main_entry(rail) or return :clear
    return :drop if entry["interface"]

    rail.unassigned_at ? :remove : :unassign
  end

  # Marks it, and takes the first step, or the next of one that stopped. Returns the change or the run, or :cleared.
  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      unless rail.dropping?
        Audit.record(actor:, action: Audit::Actions::RAIL_DROPPING, target: tenant, changes: { "rail" => rail.key })
        tenant.write_rail!(rail, state: "deleting")
      end
      own_changes.each { _1.ended!("The #{rail.posture} rail is being dropped.", actor:) }
      advance!(actor:)
    end
  end

  def advance!(actor:)
    raise ArgumentError, "#{rail.key} isn't being dropped" unless rail.dropping?

    case next_step
    when :drop then propose!("drop", "Drop #{tenant.name}'s #{rail.posture} rail", actor:)
    when :unassign then Runs.start!(job_type: "tenant_unassign", parameters: { tenant: tenant.key, step: "unassign", rail: rail.posture }, actor:)
    when :remove then propose!("remove", "Finish dropping #{tenant.name}'s #{rail.posture} rail", actor:)
    when :clear then clear!(actor:)
    else raise ArgumentError, "change ##{rail.drop_change_request_id} is merged but not applied: Plan again it"
    end
  end

  # Why a change of its may not be merged any more, or nil: what refused it when it was asked for, looked at again.
  def still_free = in_use&.then { "#{tenant.name}'s #{rail.posture} rail can't be dropped now. #{_1.what}." }

  def conflict_message = "Another tenant change was opened just now: open it from Activity, or try again."

  private

  def propose!(step, title, actor:)
    rest = step == "drop" ? [ TenantAccessRequest.new(tenant:).without_rail(rail) ].compact : root
    gone = rules_gone(rest.first) if step == "drop"
    files = [ { "tenants" => { "tenant" => tenant.key, "step" => step, "rail" => rail.key, **(gone.present? ? { "gone" => gone } : {}), "entries" => entries(step) } }, *rest ]
    change = ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "tenant", title:, actor:, files:, audit: { "tenant" => tenant.key, "rail" => rail.key, "step" => step })
    tenant.write_rail!(rail, drop_change_request_id: change.id)
    change
  end

  # The tenants file with this one's interface taken out, or without it.
  def entries(step)
    own, others = Tenant.file_entries.partition { Generated::TenantsFile.key_of(_1) == rail.key }
    step == "drop" ? (others + own.map { _1.merge("interface" => nil) }).sort_by { Generated::TenantsFile.key_of(_1) } : others
  end

  # What the tenant's rules file without this rail's takes out of the network project, by address: its own outbound rules, what
  # it reached, and the aliases that only those used. Kept with the change, whose plan may delete nothing else of the file.
  def rules_gone(file)
    return [] unless file

    before, after = ChangeRequest.tenant_access_state(tenant.key).to_h, file.dig("tenant_access", "state").to_h
    own = "module.#{Generated::TenantAccessFile.module_name(tenant.key)}"
    less = ->(names) { names.(before) - names.(after) }
    vms = ->(state) { state["vms"].to_h }
    [ *%w[egress openings].flat_map { |list| less.(->(state) { Array(state[list]).pluck("id") }).map { %(#{own}.opnsense_firewall_filter.#{list}["#{_1}"]) } },
      *less.(->(state) { vms.(state).keys }).map { %(#{own}.opnsense_firewall_alias.hosts["#{_1}"]) },
      *less.(->(state) { vms.(state).flat_map { |vm, spec| spec["ports"].to_h.keys.map { "#{vm}/#{_1}" } } }).map { %(#{own}.opnsense_firewall_alias.ports["#{_1}"]) } ]
  end

  def root = Generated::TenantRoot.rails_entry(tenant:, bucket: Integration.for("state_bucket").settings.fetch("bucket"), except: rail)

  # Main has nothing of it: its changes' pull requests still open are closed, and it goes.
  def clear!(actor:)
    own_changes.each { _1.failed? && _1.plan_again? ? _1.ended!("The #{rail.posture} rail was dropped.", actor:) : (_1.close_pull!(actor:) if _1.tenant_rail == rail.key) }
    Audit.record(actor:, action: Audit::Actions::RAIL_DROPPED, target: tenant, changes: { "rail" => rail.key, "vlan" => rail.vlan_id, "subnet" => rail.cidr })
    tenant.forget_rail!(rail)
    :cleared
  end

  # An instance whose rail isn't known may be on it, unless main never had it.
  def maybe_on_it
    return if tenant.main_entry(rail).nil?

    unclear, unread = tenant.unread_instances
    return Blocked.new(what: "Name the rail of #{TenantRail.words(unclear)} in #{unclear.one? ? 'its file' : 'their files'}, or retire #{unclear.one? ? 'it' : 'them'}, first") if unclear.any?

    Blocked.new(what: "Refresh its instances first: #{TenantRail.words(unread)} may be on it") if unread.any?
  end

  # Those that it points to.
  def own_changes = [ rail.change_request, rail.assign_change_request, rail.drop_change_request ].compact.uniq

  # Whose rules it is the source of, on main or in an open change.
  def rules_from_it
    from = ->(rule) { rule["from"] == "tenant" && rule["source"] == rail.key }
    own = ChangeRequest.access_states.filter_map { |name, states| name if states.any? { _1["grants"].to_a.any?(&from) } }
    (own + ChangeRequest.tenant_access_states.filter_map { |key, states| key if states.any? { _1["rules"].any?(&from) } }).sort
  end

  # What it waits for, once nothing is on it.
  def waits
    open = ChangeRequest.pending.find_by(target_path: Generated::TenantsFile::PATH) || (ChangeRequest.pending_tenant_access(tenant.key) if next_step == :drop)
    open ||= own_changes.find(&:merge_unknown?)
    return Blocked.new(what: "Change ##{open.id} comes first", change: open) if open

    Blocked.new(what: "Wait for OPNsense's run to end") if tenant.assigning? || tenant.unassigning?
  end

  def reset_checks
    remove_instance_variable(:@blocked) if defined?(@blocked)
    tenant.reload
    @rail = tenant.all_rails.find { _1.key == rail.key } || rail
  end

  def droppable
    return errors.add(:base, "It's #{tenant.name}'s only rail.") unless tenant.several_rails?

    blocked&.then { errors.add(:base, "#{_1.what}.") }
  end
end

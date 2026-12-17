# Change an instance's access policies (ACCESS-POLICIES, ACCESS-EGRESS, FR-6.2, FR-6.3, FR-6.5; mockup access.html): one
# operation on what main has (expose ports, stop exposing, grant access, revoke it, allow egress to an OPNsense alias,
# stop it), proposed as a change of tf-config/projects/network/access_<name>.tf, planned by Terraform in
# the network project and applied after approval. A file with nothing left in it is deleted.
#
# With tenants (ACCESS-SEGMENTS, ADR 0021 section 3): a VM on a tenant's network takes grants from a tenant, a legacy
# network or a VM still on one, and the internet as its tenant's posture allows (AccessPosture, ADR 0024: public all of
# them, protected no internet, private only protected tenants). A grant from its own tenant isn't needed: they share a VLAN. A VM in a tenant is never a
# source itself, since OPNsense can't tell one VM of a VLAN from another, and its egress is its tenant's.
#
# ACCESS-V3 (owner, 2026-12-15): add_inbound exposes a port (unless the VM exposes it already) and grants its source in
# one change, both checked together, so a refused grant leaves no exposure; remove_inbound revokes a grant and stops
# exposing its port once nothing else may reach it; note edits a rule's note. While the file's change waits for approval,
# a new operation joins it instead of being refused: it applies to the change's file, which is pushed as a new commit on
# its branch and planned again (Runs::ProposeJob). Which sources a posture takes: AccessPosture.
class AccessRequest
  include ActiveModel::Model

  OPERATIONS = %w[expose unexpose grant revoke egress unegress add_inbound remove_inbound note].freeze

  attr_reader :instance, :operation, :params

  validate :changeable
  validate :operation_known, if: -> { errors.none? }
  validate :fits, if: -> { errors.none? }

  def initialize(instance:, operation: nil, params: {})
    @instance = instance
    @operation = operation.to_s
    @params = params.to_h.stringify_keys
  end

  # What main has, or a fresh state for an instance with none yet.
  def current
    return @current if defined?(@current)

    state = ChangeRequest.access_state(instance) || { "network" => instance_network, "host" => instance.dns_name.to_s, "exposures" => {}, "grants" => [], "egress" => [] }
    # A VM that moved since its file was written: the next change writes it as its tenant's.
    state = state.merge("network" => Generated::InstanceFile::TENANT, "tenant" => tenant.key) if in_tenant? && tenant && state["tenant"] != tenant.key
    @current = state
  end

  # Whether the VM is on a tenant's network, as main has it, and that tenant: its own new tenant, or the new tenant of its
  # legacy tenant's name (an ADR 0021 tenant TENANT-RENAME mapped).
  def in_tenant? = defined?(@in_tenant) ? @in_tenant : (@in_tenant = Tenant.placed?(instance))

  def tenant = (@tenant ||= Tenant.by_key(instance.tenant)&.network_tenant)

  # The instance's network: its tenant, else as its generated file says, else as its access file has it, else unknown
  # (imported VMs).
  def instance_network
    return Generated::InstanceFile::TENANT if in_tenant?

    ChangeRequest.generated_values(instance)&.fetch("network", "public") || ChangeRequest.access_state(instance)&.fetch("network")
  end

  def network_known? = current["network"].present?

  def grants = current["grants"]

  def pending_change
    return @pending_change if defined?(@pending_change)

    @pending_change = ChangeRequest.pending_access(instance)
  end

  def pending_move
    return @pending_move if defined?(@pending_move)

    @pending_move = ChangeRequest.pending_move_of(instance)
  end

  # Why access can't be changed here at all, or nil.
  def refusal
    return "#{instance.name} has no DNS record yet: change its access once main is applied." if instance.dns_name.blank? || !instance.in_state
    # ACCESS-PORTS: once its tenant's rules are in the tenant's own file (AccessMigration), or moving there, its own file is gone.
    if in_tenant? && tenant && (ChangeRequest.tenant_access_state(tenant.key) || ChangeRequest.pending_tenant_access(tenant.key))
      return "#{instance.name}'s rules are tenant #{tenant.name}'s now: change them on the tenant's Access tab."
    end
    return pending_refusal if pending_change && !joining?
    # A move stops matching its egress and the grants from it (MoveRequest), so neither is added while one is on its way.
    return "Change ##{pending_move.id} moves #{instance.name} into tenant #{pending_move.target_label}: change its access once it's applied." if pending_move
    return ChangeRequest.hold_refusal([ Tenants::Roots::NETWORK ]) if ChangeRequest.hold_refusal([ Tenants::Roots::NETWORK ]) # access changes wait for a move

    nil
  end

  # Whether a new operation joins the file's open change: one waiting for approval, not merged, with its pull request
  # open and planned (its branch's head known). Any other pending change is refused, as before.
  def self.joinable?(change) = change.present? && change.waiting_for_approval? && !change.merged? && change.pr_number.present? && change.head_sha.present?

  def joining? = self.class.joinable?(pending_change)

  def pending_refusal
    case pending_change.state
    when "proposing" then "Change ##{pending_change.id} for #{instance.name}'s access is being planned: add to it once its plan waits for approval."
    when "applying" then "Change ##{pending_change.id} for #{instance.name}'s access is being applied: change it again once it's done."
    else "Change ##{pending_change.id} for #{instance.name}'s access is still open."
    end
  end

  # What the operation applies to: the joined change's file, or main's.
  def base
    return @base if defined?(@base)

    return @base = current unless joining?

    # A change that deletes the file starts from nothing; one written before the VM moved, as its tenant's (as current).
    state = pending_change.files.first["access"]&.fetch("state") || current.merge("exposures" => {}, "grants" => [], "egress" => [])
    state = state.merge("network" => Generated::InstanceFile::TENANT, "tenant" => tenant.key) if in_tenant? && tenant && state["tenant"] != tenant.key
    @base = state
  end

  # The posture the VM's place gives it (AccessPosture): its tenant's, or a legacy /24's.
  def posture = (@posture ||= AccessPosture.new(tenant: in_tenant? ? tenant : nil, network: current["network"]))

  # Instances a grant can come from: every current one but this still on a legacy network, with the network each was
  # requested on, if known. A VM in a tenant is never a source (ADR 0021 section 3): its tenant is.
  def source_instances
    @source_instances ||= Instance.current.where.not(id: instance.id).where.not(dns_name: [ nil, "" ]).order(:name).to_a.then { _1 - Tenant.placed_among(_1) }
  end

  # Tenants a grant can come from: every ready one, this VM's own among them (the form says it needs no rule).
  def source_tenants = Tenant.current.networked.where(state: "ready").order(:key)

  # The kinds of source this VM's tenant takes, by its posture (AccessPosture, ADR 0024): nil for a VM on a legacy
  # network, which takes every source as before.
  def accepted_sources
    return nil unless in_tenant? && tenant

    AccessPosture.accepted_by(tenant.posture)
  end

  # A grant from this VM's own tenant, made before it moved there: its tenant needs no rule, so it's dead weight.
  def own_tenant_grant?(grant) = in_tenant? && grant["from"] == "tenant" && grant["source"] == tenant&.key

  # The egress of this VM's tenant held in its other VMs' files, on main or in their open access changes: [[vm, egress]],
  # each VM an Instance. A tenant's egress is all of them.
  def tenant_egress
    return [] unless in_tenant?

    @tenant_egress ||= self.class.tenant_egress_of(tenant, except: instance)
  end

  # The same for any tenant (a move's target, TENANT-MOVE): its VMs' egress but except's, [[vm, egress]].
  def self.tenant_egress_of(tenant, except:)
    states = ChangeRequest.access_states
    Tenant.placed_among(Instance.current.where(tenant: tenant&.placement_keys.to_a).where.not(id: except.id).order(:name))
          .flat_map { |vm| states[vm.name].flat_map { Array(_1["egress"]) }.uniq { _1.values_at("alias", "ports", "protocol") }.map { [ vm, _1 ] } }
  end

  # A grant from an instance retired since: its rule stays until it's revoked here (review R153-6).
  def gone_source?(grant)
    @current_names ||= Instance.current.pluck(:name).to_set
    grant["from"] == "instance" && !@current_names.include?(grant["source"])
  end

  # A grant from an instance on the same network never crosses OPNsense, so it can't be enforced (FR-6.3).
  def same_network?(grant) = grant["from"] == "instance" ? grant["source_network"] == current["network"] : (grant["from"] == "network" && grant["source"] == current["network"])

  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      path = Generated::AccessFile.path_for(instance.name)
      files = @file.empty? ? [ { "delete" => path } ] : [ { "access" => { "name" => instance.name, "state" => @file.state } } ]
      next join!(files, actor) if joining?

      ChangeRequest.propose!(root: Tenants::Roots::NETWORK, title: title.first(120), kind: "access", files:, actor:, audit: { "operation" => operation })
    end
  end

  # What the drawer and its button say the submit does: "Open change", or "Add to change #71".
  def submit_label = joining? ? "Add to change ##{pending_change.id}" : "Open change"

  private

  # The open change takes the new file: back to proposing, with a propose run that pushes it as a new commit on the
  # change's branch and plans it again. Checked again under the change's row lock: an approval or a plan that started
  # since leaves it as it is, and the form says so.
  def join!(files, actor)
    change = pending_change
    change.lock!
    unless self.class.joinable?(change)
      errors.add(:base, "Change ##{change.id} moved on just now: try again.")
      raise ActiveRecord::Rollback
    end

    joined = "#{change.title}; #{title.downcase_first}"
    # What it was, so a join that pushes nothing puts it back as it was (Runs::ProposeJob#undo_join); also what marks the
    # propose run as a join.
    before = { "files" => change.files, "title" => change.title, "plan_run_id" => change.plan_run_id, "plan_hash" => change.plan_hash, "head_sha" => change.head_sha,
               "needs_power_off" => change.needs_power_off, "operation_title" => title.first(120) }
    change.update!(files:, title: joined.length <= 120 ? joined : "Change #{instance.name}'s access", state: "proposing", failure: nil, joined_from: before)
    Runs.start!(job_type: "propose", parameters: { root: Tenants::Roots::NETWORK, change_request: change.id }, actor:)
    Audit.record(actor:, action: Audit::Actions::CHANGE_JOINED, target: change, changes: { "files" => change.paths, "operation" => operation })
    change
  end

  def reset_checks
    %i[@pending_change @pending_move @current @base @posture @in_tenant @tenant @tenant_egress @source_instances].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
  end

  def title
    case operation
    when "expose" then "Expose #{params['name']} on #{instance.name}"
    when "unexpose" then "Stop exposing #{params['name']} on #{instance.name}"
    when "grant" then "Grant #{params['exposure']} on #{instance.name} to #{grant_source_label}"
    when "revoke" then "Revoke a grant on #{instance.name}"
    when "add_inbound" then "Allow #{grant_source_label} on #{inbound_ports} into #{instance.name}"
    when "remove_inbound" then params["id"].present? ? "Remove a rule into #{instance.name}" : "Stop exposing #{params['name']} on #{instance.name}"
    when "note" then "Edit a note on #{instance.name}'s access"
    when "egress" then "Allow #{instance.name} egress to #{params['alias']}"
    else "Stop #{instance.name}'s egress to an alias"
    end
  end

  def grant_source_label = params["from"] == "internet" ? "the internet" : "#{params['from']} #{params['source']}"

  def inbound_ports = "#{parsed_ports.join(',')}/#{params['protocol'].to_s.downcase}"

  def parsed_ports = params["ports"].to_s.split(/[\s,]+/).reject(&:empty?).map { _1.tr("-", ":") }

  # The posture's limits, a tenant's own VMs, and no VM in a tenant as a source (ADR 0021 sections 2 and 3, ADR 0024).
  def check_tenant_source(grant)
    if grant["from"] == "tenant"
      source = source_tenants.find_by(key: grant["source"].to_s) or raise ArgumentError, "#{grant['source'].presence || 'that'} isn't a ready tenant"
      if in_tenant? && source.key == tenant&.key
        raise ArgumentError, "already allowed inside this tenant: #{instance.name} and tenant #{source.name}'s other VMs reach each other freely, so no rule is needed"
      end
    end
    return if accepted_sources.nil? || posture.accepts?(grant["from"], source_tenant: source)
    limited = grant["from"] == "internet" || AccessPosture::TENANT_SOURCES.key?(tenant.posture)
    raise ArgumentError, "#{instance.name} is in a #{tenant.posture} tenant, which #{AccessPosture.limit(tenant.posture)}" if limited

    raise ArgumentError, "#{grant['from']} isn't a source #{instance.name}'s #{tenant.posture} tenant takes"
  end

  def changeable
    reason = refusal
    errors.add(:base, reason) if reason
  end

  def operation_known
    errors.add(:base, "Choose what to change.") unless OPERATIONS.include?(operation)
  end

  def fits
    state = send(:"after_#{operation}", base.deep_dup)
    state["network"] = params["network"] if !network_known? && params["network"].present?
    raise ArgumentError, "Choose the network #{instance.name} is on: its file doesn't say" if state["network"].blank?

    @file = Generated::AccessFile.new(name: instance.name, state:)
    errors.add(:base, "That changes nothing.") if @file.state == (joining? ? base : ChangeRequest.access_state(instance))
  rescue ArgumentError => e
    errors.add(:base, e.message.upcase_first)
  end

  def after_expose(state)
    name = params["name"].to_s.strip
    raise ArgumentError, "#{name} is exposed already" if state["exposures"].key?(name)

    state["exposures"][name] = { "ports" => parsed_ports, "protocol" => params["protocol"].to_s }
    state
  end

  # A port and who may reach it, in one change (ACCESS-V3): the port the VM exposes already with these ports and protocol,
  # by its name, else a new exposure of the name given; then the grant. A refused grant refuses both.
  def after_add_inbound(state)
    raise ArgumentError, "choose the ports, such as 443 or 8000-8010" if parsed_ports.empty?

    exposed = state["exposures"].find { |_, spec| spec["ports"] == parsed_ports && spec["protocol"] == params["protocol"].to_s }&.first
    name = exposed || params["name"].to_s.strip
    if exposed.nil?
      raise ArgumentError, "#{name} is exposed already on other ports: give this port another name" if state["exposures"].key?(name)

      state = after_expose(state)
    end
    @params = params.merge("exposure" => name)
    source = params["from"] == "internet" ? nil : params["source"].to_s
    held = state["grants"].any? { _1["exposure"] == name && _1["from"] == params["from"].to_s && _1["source"] == source && _1["wan_port"] == wan_port_param }
    raise ArgumentError, "that source may reach #{name} already" if held

    after_grant(state)
  end

  def wan_port_param = params["from"] == "internet" ? Integer(params["wan_port"].to_s, 10, exception: false) : nil

  # Removes a rule: a grant (id), and the port it's on once nothing else may reach it; or a port nobody may reach (name).
  def after_remove_inbound(state)
    return after_unexpose(state) if params["id"].blank?

    grant = state["grants"].find { _1["id"] == params["id"].to_s } or raise ArgumentError, "that rule isn't there any more"
    state["grants"].delete(grant)
    state["exposures"].delete(grant["exposure"]) if state["grants"].none? { _1["exposure"] == grant["exposure"] }
    state
  end

  # A rule's note: a grant's or an egress grant's reason.
  def after_note(state)
    rule = (state["grants"] + state["egress"]).find { _1["id"] == params["id"].to_s } or raise ArgumentError, "that rule isn't there any more"
    rule["reason"] = params["reason"].to_s.strip.first(200)
    state
  end

  def after_unexpose(state)
    name = params["name"].to_s
    raise ArgumentError, "#{name} isn't exposed" unless state["exposures"].delete(name)

    state["grants"].reject! { _1["exposure"] == name } # its grants go with it
    state
  end

  def after_grant(state)
    grant = { "id" => Generated::AccessFile.new_id("g"), "exposure" => params["exposure"].to_s, "from" => params["from"].to_s, "reason" => params["reason"].to_s.strip.first(200) }
    case grant["from"]
    when "instance"
      source = source_instances.find { _1.name == params["source"].to_s }
      if source.nil? && (placed = Instance.current.find_by(name: params["source"].to_s)) && Tenant.placed?(placed)
        on = Tenant.by_key(placed.tenant)&.network_tenant&.name || Tenants::Roots.name_of(placed.tenant)
        raise ArgumentError, "#{placed.name} is in tenant #{on}: grant from tenant #{on}, since OPNsense can't tell one VM in a tenant from another"
      end
      raise ArgumentError, "#{params['source']} isn't an instance a grant can come from" unless source
      moving = ChangeRequest.pending_move_of(source)
      raise ArgumentError, "#{source.name} is moving into tenant #{moving.target_label} (change ##{moving.id}), which leaves its address: grant from it once it's applied" if moving
      # As its file says, or its access file, or the last plan read it (MoveRequest.network_of), or the form.
      network = ChangeRequest.generated_values(source)&.fetch("network", "public") || ChangeRequest.access_state(source)&.fetch("network") ||
                (source.network if Generated::InstanceFile.networks.key?(source.network)) || params["source_network"].to_s
      raise ArgumentError, "the console doesn't know #{source.name}'s network: choose it as the source's network" if network.blank?
      grant.merge!("source" => source.name, "source_host" => source.dns_name, "source_network" => network)
    when "network", "tenant" then grant["source"] = params["source"].to_s
    when "internet"
      grant["wan_port"] = Integer(params["wan_port"].to_s, 10, exception: false) || raise(ArgumentError, "the WAN port must be a number")
      if (taken = wan_port_holder(grant["wan_port"], state))
        raise ArgumentError, "WAN port #{grant['wan_port']} is forwarded to #{taken} already: two forwards of one port conflict"
      end
    end
    check_tenant_source(grant)
    if same_network?(grant) && params["confirm_same_network"] != "1"
      raise ArgumentError, "the source is on #{instance.name}'s own network, so its traffic never crosses OPNsense and the grant can't be enforced: confirm to record it anyway"
    end

    state["grants"] << grant
    state
  end

  # Which instance's internet grant forwards this WAN port, on main or in an open change, if any (review R153-5).
  def wan_port_holder(port, state)
    holds = ->(s) { s["grants"].to_a.any? { _1["from"] == "internet" && _1["wan_port"] == port } }
    return instance.name if holds.(state)

    ChangeRequest.access_states.find { |name, states| name != instance.name && states.any?(&holds) }&.first ||
      ChangeRequest.tenant_access_states.find { |_, states| states.any? { |s| s["rules"].any? { |r| r["from"] == "internet" && r["targets"].any? { _1["wan_port"] == port } } } }&.then { "tenant #{_1.first}'s rules" }
  end

  def after_revoke(state)
    raise ArgumentError, "that grant isn't on main" unless state["grants"].reject! { _1["id"] == params["id"].to_s }

    state
  end

  def after_egress(state)
    # Only an alias the owner made in OPNsense, as the latest sync found it (FR-6.5).
    unless OpnsenseAlias.present.exists?(name: params["alias"].to_s)
      raise ArgumentError, "#{params['alias'].presence || 'that'} isn't an alias OPNsense listed at the last sync: make it in OPNsense, then Sync now"
    end

    egress = { "id" => Generated::AccessFile.new_id("e"), "alias" => params["alias"].to_s, "ports" => params["ports"].to_s.strip.tr("-", ":"),
               "protocol" => params["protocol"].to_s, "reason" => params["reason"].to_s.strip.first(200) }
    same = ->(other) { other.values_at("alias", "ports", "protocol") == egress.values_at("alias", "ports", "protocol") }
    if (held = tenant_egress.find { |_, other| same.(other) })
      raise ArgumentError, "tenant #{tenant.name} already reaches #{egress['alias']} on #{egress['ports']}/#{egress['protocol'].downcase}, through #{held.first.name}'s grant"
    end

    state["egress"] << egress
    state
  end

  def after_unegress(state)
    raise ArgumentError, "that egress grant isn't on main" unless state["egress"].reject! { _1["id"] == params["id"].to_s }

    state
  end
end

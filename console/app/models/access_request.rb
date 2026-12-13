# Change an instance's access policies (ACCESS-POLICIES, ACCESS-EGRESS, FR-6.2, FR-6.3, FR-6.5; mockup access.html): one
# operation on what main has (expose ports, stop exposing, grant access, revoke it, allow egress to an OPNsense alias,
# stop it), proposed as a change of tf-config/projects/network/access_<name>.tf, planned by Terraform in
# the network project and applied after approval. A file with nothing left in it is deleted.
#
# With tenants (ACCESS-SEGMENTS, ADR 0021 section 3): a VM on a tenant's network takes grants from a tenant, a legacy
# network or a VM still on one, and the internet as its tenant's posture allows (public all three, protected no
# internet, private nothing). A grant from its own tenant isn't needed: they share a VLAN. A VM in a tenant is never a
# source itself, since OPNsense can't tell one VM of a VLAN from another, and its egress is its tenant's.
class AccessRequest
  include ActiveModel::Model

  OPERATIONS = %w[expose unexpose grant revoke egress unegress].freeze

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

  def exposures = current["exposures"]

  def grants = current["grants"]

  def egress = current["egress"]

  # The owner's aliases, for the egress form; and those an egress grant names that the last sync didn't find.
  def aliases = OpnsenseAlias.present.order(:name)

  def missing_aliases
    @missing_aliases ||= egress.map { _1["alias"] } - OpnsenseAlias.present.where(name: egress.map { _1["alias"] }).pluck(:name)
  end

  def pending_change
    return @pending_change if defined?(@pending_change)

    @pending_change = ChangeRequest.pending_access(instance)
  end

  def pending_move
    return @pending_move if defined?(@pending_move)

    @pending_move = ChangeRequest.pending_for(instance)&.then { _1.kind == "move" ? _1 : nil }
  end

  # Why access can't be changed here at all, or nil.
  def refusal
    return "#{instance.name} has no DNS record yet: change its access once main is applied." if instance.dns_name.blank? || !instance.in_state
    return "Change ##{pending_change.id} for #{instance.name}'s access is still open." if pending_change
    # A move stops matching its egress and the grants from it (MoveRequest), so neither is added while one is on its way.
    return "Change ##{pending_move.id} moves #{instance.name} into its tenant: change its access once it's applied." if pending_move

    nil
  end

  # Instances a grant can come from: every current one but this still on a legacy network, with the network each was
  # requested on, if known. A VM in a tenant is never a source (ADR 0021 section 3): its tenant is.
  def source_instances
    @source_instances ||= Instance.current.where.not(id: instance.id).where.not(dns_name: [ nil, "" ]).order(:name).to_a.then { _1 - Tenant.placed_among(_1) }
  end

  # Tenants a grant can come from: every ready one, this VM's own among them (the form says it needs no rule).
  def source_tenants = Tenant.current.networked.where(state: "ready").order(:key)

  # The sources this VM's tenant takes, by its posture (ADR 0021 section 2, proposed): nil for a VM on a legacy network,
  # which takes every source as before.
  def accepted_sources
    return nil unless in_tenant? && tenant

    self.class.accepted_by(tenant.posture)
  end

  ACCEPTED = { "public" => %w[tenant network instance internet], "protected" => %w[tenant network instance], "private" => [] }.freeze

  # The sources a tenant of this posture takes grants from (ADR 0021 section 2); a move into it, the access file and
  # modules/access check the same.
  def self.accepted_by(posture) = ACCEPTED.fetch(posture.to_s, [])

  # A grant from this VM's own tenant, made before it moved there: its tenant needs no rule, so it's dead weight.
  def own_tenant_grant?(grant) = in_tenant? && grant["from"] == "tenant" && grant["source"] == tenant&.key

  # A grant from an instance that has moved into a tenant since: its rule no longer matches its traffic.
  def moved_source?(grant)
    grant["from"] == "instance" && (source = Instance.current.find_by(name: grant["source"])) && Tenant.placed?(source)
  end

  # The egress of this VM's tenant held in its other VMs' files, on main or in their open access changes: [[vm, egress]],
  # each VM an Instance. A tenant's egress is all of them.
  def tenant_egress
    return [] unless in_tenant?

    @tenant_egress ||= begin
      states = ChangeRequest.access_states
      Tenant.placed_among(Instance.current.where(tenant: tenant&.placement_keys.to_a).where.not(id: instance.id).order(:name))
            .flat_map { |vm| states[vm.name].flat_map { Array(_1["egress"]) }.uniq { _1.values_at("alias", "ports", "protocol") }.map { [ vm, _1 ] } }
    end
  end

  # Egress a VM in a tenant holds that a tenant of this posture's other VMs hold already, by alias, ports and protocol.
  def held_elsewhere?(egress) = tenant_egress.any? { |_, other| other.values_at("alias", "ports", "protocol") == egress.values_at("alias", "ports", "protocol") }

  # A grant from an instance retired since: its rule stays until it's revoked here (review R153-6).
  def gone_source?(grant)
    @current_names ||= Instance.current.pluck(:name).to_set
    grant["from"] == "instance" && !@current_names.include?(grant["source"])
  end

  # A grant from an instance on the same network never crosses OPNsense, so it can't be enforced (FR-6.3).
  def same_network?(grant) = grant["from"] == "instance" ? grant["source_network"] == current["network"] : (grant["from"] == "network" && grant["source"] == current["network"])

  # After a move (Runs::ApplyJob): the VM's access file, if it has one, is written again as its tenant's, so its egress
  # becomes the tenant's (ADR 0021 section 3). A change of the network project, opened by the worker. Returns it, or nil
  # when there's nothing to follow or a change of its access is already open.
  #
  # It never copies what the tenant won't take: grants its posture refuses (MoveRequest refuses such a move, so this is
  # a backstop), nor egress another VM of the tenant holds already, which would be the same rule twice.
  def self.follow_move!(instance, actor:)
    form = new(instance:)
    state = ChangeRequest.access_state(instance)
    return nil if state.nil? || !form.in_tenant? || state["network"] == Generated::InstanceFile::TENANT || form.pending_change

    accepted = form.accepted_sources || ACCEPTED.fetch("public")
    followed = form.current.merge("grants" => form.grants.select { accepted.include?(_1["from"]) }, "egress" => form.egress.reject { form.held_elsewhere?(_1) })
    file = Generated::AccessFile.new(name: instance.name, state: followed)
    ChangeRequest.propose!(root: Tenants::Roots::NETWORK, title: "#{instance.name}'s access follows it onto tenant #{form.tenant.name}", kind: "access",
                           files: [ { "access" => { "name" => instance.name, "state" => file.state } } ], actor:, audit: { "operation" => "move" })
  end

  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      path = Generated::AccessFile.path_for(instance.name)
      files = @file.empty? ? [ { "delete" => path } ] : [ { "access" => { "name" => instance.name, "state" => @file.state } } ]
      ChangeRequest.propose!(root: Tenants::Roots::NETWORK, title: title.first(120), kind: "access", files:, actor:, audit: { "operation" => operation })
    end
  end

  private

  def reset_checks
    %i[@pending_change @pending_move @current @in_tenant @tenant @tenant_egress @source_instances].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
  end

  def title
    case operation
    when "expose" then "Expose #{params['name']} on #{instance.name}"
    when "unexpose" then "Stop exposing #{params['name']} on #{instance.name}"
    when "grant" then "Grant #{params['exposure']} on #{instance.name} to #{grant_source_label}"
    when "revoke" then "Revoke a grant on #{instance.name}"
    when "egress" then "Allow #{instance.name} egress to #{params['alias']}"
    else "Stop #{instance.name}'s egress to an alias"
    end
  end

  def grant_source_label = params["from"] == "internet" ? "the internet" : "#{params['from']} #{params['source']}"

  # The posture's limits, a tenant's own VMs, and no VM in a tenant as a source (ADR 0021 sections 2 and 3).
  def check_tenant_source(grant)
    accepted = accepted_sources
    if accepted && !accepted.include?(grant["from"])
      raise ArgumentError, "#{instance.name} is in a private tenant: it takes no grants, apart from the baseline's management flows" if accepted.empty?

      raise ArgumentError, "#{instance.name} is in a #{tenant.posture} tenant, which takes no grants from the internet" if grant["from"] == "internet"

      raise ArgumentError, "#{grant['from']} isn't a source #{instance.name}'s #{tenant.posture} tenant takes"
    end
    return unless grant["from"] == "tenant"

    source = source_tenants.find_by(key: grant["source"].to_s) or raise ArgumentError, "#{grant['source'].presence || 'that'} isn't a ready tenant"
    return unless in_tenant? && source.key == tenant&.key

    raise ArgumentError, "already allowed inside this tenant: #{instance.name} and tenant #{source.name}'s other VMs reach each other freely, so no rule is needed"
  end

  def changeable
    reason = refusal
    errors.add(:base, reason) if reason
  end

  def operation_known
    errors.add(:base, "Choose what to change.") unless OPERATIONS.include?(operation)
  end

  def fits
    state = send(:"after_#{operation}", current.deep_dup)
    state["network"] = params["network"] if !network_known? && params["network"].present?
    raise ArgumentError, "Choose the network #{instance.name} is on: its file doesn't say" if state["network"].blank?

    @file = Generated::AccessFile.new(name: instance.name, state:)
    errors.add(:base, "That changes nothing.") if @file.state == ChangeRequest.access_state(instance)
  rescue ArgumentError => e
    errors.add(:base, e.message.upcase_first)
  end

  def after_expose(state)
    name = params["name"].to_s.strip
    raise ArgumentError, "#{name} is exposed already" if state["exposures"].key?(name)

    state["exposures"][name] = { "ports" => params["ports"].to_s.split(/[\s,]+/).reject(&:empty?).map { _1.tr("-", ":") }, "protocol" => params["protocol"].to_s }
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
      moving = ChangeRequest.pending_for(source)
      raise ArgumentError, "#{source.name} is moving into its tenant (change ##{moving.id}), which leaves its legacy address: grant from it once it's applied" if moving&.kind == "move"
      network = ChangeRequest.generated_values(source)&.fetch("network", "public") || ChangeRequest.access_state(source)&.fetch("network") || params["source_network"].to_s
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

    ChangeRequest.access_states.find { |name, states| name != instance.name && states.any?(&holds) }&.first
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

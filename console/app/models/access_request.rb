# Change an instance's access policies (ACCESS-POLICIES, ACCESS-EGRESS, FR-6.2, FR-6.3, FR-6.5; mockup access.html): one
# operation on what main has (expose ports, stop exposing, grant access, revoke it, allow egress to an OPNsense alias,
# stop it), proposed as a change of tf-config/projects/network/access_<name>.tf, planned by Terraform in the network
# project and applied after approval. A file with nothing left in it is deleted.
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

    @current = ChangeRequest.access_state(instance) || { "network" => instance_network, "host" => instance.dns_name.to_s, "exposures" => {}, "grants" => [], "egress" => [] }
  end

  # The instance's network: as its generated file says, else as its access file has it, else unknown (imported VMs).
  def instance_network = ChangeRequest.generated_values(instance)&.fetch("network", "public") || ChangeRequest.access_state(instance)&.fetch("network")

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
    # Grants for a VM in its project's tenant come from tenants (ADR 0021 section 3), which the access file doesn't hold yet.
    return "#{instance.name} is in tenant #{instance.project}: grants for VMs in a tenant aren't built yet, so change its access in a pull request for now." if Tenant.placed?(instance)
    # A move stops matching its egress and the grants from it (MoveRequest), so neither is added while one is on its way.
    return "Change ##{pending_move.id} moves #{instance.name} into its tenant: change its access once it's applied." if pending_move

    nil
  end

  # Instances a grant can come from: every current one but this, with the network each was requested on, if known.
  def source_instances = Instance.current.where.not(id: instance.id).where.not(dns_name: [ nil, "" ]).order(:name)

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
      ChangeRequest.propose!(project: Projects::NETWORK, title: title.first(120), kind: "access", files:, actor:, audit: { "operation" => operation })
    end
  end

  private

  def reset_checks
    %i[@pending_change @pending_move @current].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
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
      source = source_instances.find_by(name: params["source"].to_s) or raise ArgumentError, "#{params['source']} isn't an instance a grant can come from"
      moving = ChangeRequest.pending_for(source)
      raise ArgumentError, "#{source.name} is moving into its tenant (change ##{moving.id}), which leaves its legacy address: grant from it once it's applied" if moving&.kind == "move"
      network = ChangeRequest.generated_values(source)&.fetch("network", "public") || ChangeRequest.access_state(source)&.fetch("network") || params["source_network"].to_s
      raise ArgumentError, "the console doesn't know #{source.name}'s network: choose it as the source's network" if network.blank?
      grant.merge!("source" => source.name, "source_host" => source.dns_name, "source_network" => network)
    when "network" then grant["source"] = params["source"].to_s
    when "internet"
      grant["wan_port"] = Integer(params["wan_port"].to_s, 10, exception: false) || raise(ArgumentError, "the WAN port must be a number")
      if (taken = wan_port_holder(grant["wan_port"], state))
        raise ArgumentError, "WAN port #{grant['wan_port']} is forwarded to #{taken} already: two forwards of one port conflict"
      end
    end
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

    state["egress"] << { "id" => Generated::AccessFile.new_id("e"), "alias" => params["alias"].to_s, "ports" => params["ports"].to_s.strip.tr("-", ":"),
                         "protocol" => params["protocol"].to_s, "reason" => params["reason"].to_s.strip.first(200) }
    state
  end

  def after_unegress(state)
    raise ArgumentError, "that egress grant isn't on main" unless state["egress"].reject! { _1["id"] == params["id"].to_s }

    state
  end
end

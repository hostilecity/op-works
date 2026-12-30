# Retire an instance (P2-RESIZE-RETIRE, FR-2.3; mockup instance.html card F): a change that deletes its generated file,
# so applying main destroys the VM and its disk. Its volumes are kept (VOLUME-DISKS, ADR 0017): the same change writes
# them, unattached, into volumes_<name>.tf in its root, which the Disks screen lists. Typing the name is checked by the controller (ConfirmsName). A
# protected instance is never retired (FR-1.2; the plan check refuses it again), and only a file the console generated
# is deleted. Once it is applied, the worker retires its Fleet Security host, if the console pre-registered it (ADR 0015).
class RetireRequest
  include ActiveModel::Model
  include BlocksSetting

  attr_reader :instance

  validate :retirable

  def initialize(instance:)
    @instance = instance
    super()
  end

  # Why it can't be retired here, or nil. The Retire card shows its short reason in place of the button (SETTINGS-TAB).
  def blocked = blocked_by_instance || blocked_by_change || blocked_by_hold([ instance.tenant, Tenants::Roots::NETWORK ]) || blocked_by_backup || blocked_by_access

  # Its tenant's rules on main that target it (ACCESS-PORTS): retiring it takes it out of each, and a rule left with no
  # target is removed, in a change of the tenant's file opened beside the retire. Listed in the Retire dialog.
  def rules_losing
    return [] unless rules_tenant

    ChangeRequest.tenant_access_state(rules_tenant.key).to_h["rules"].to_a.select { |rule| rule["targets"].any? { _1["vm"] == instance.name } }
  end

  # What its exposed ports open to the rail in front (RailOpenings), which goes with it.
  def openings_losing = rules_tenant ? ChangeRequest.tenant_access_state(rules_tenant.key).to_h["openings"].to_a.select { _1["vm"] == instance.name } : []

  # The rules it leaves that keep no target, and so are removed.
  def rules_removed = rules_losing.select { |rule| rule["targets"].all? { _1["vm"] == instance.name } }

  # The tenant's egress this VM holds in its access file (MoveRequest.tenant_egress_of): retiring it removes that egress
  # for every VM of the tenant, so the dialog and the run say so (a warning: the same egress can't be added on another VM
  # while this one holds it, so it's added again once the removal is applied).
  def tenant_egress = Tenant.placed?(instance) ? ChangeRequest.access_state(instance)&.fetch("egress", nil).to_a : []

  # Cloudflare Tunnel on main (CLOUDFLARE-TUNNEL-SERVICE; owner, 2026-12-17): the retire deletes its tunnel file too, so
  # its apply destroys the tunnel and its routes' records with the instance.
  def tunnel? = InstanceService.for(instance)&.state == "generated" && InstanceService.for(instance).services.key?(ServiceCatalog::TUNNEL)

  def self.egress_words(egress) = egress.map { "#{_1['alias']} on #{_1['ports']}/#{_1['protocol'].downcase}" }.to_sentence

  # Under the same lock as requests and resizes, checked again there (review R91-1).
  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      # With Cloudflare Tunnel or Cloudflare Access, their files go in the same change (owner, 2026-12-17).
      files = [ { "delete" => instance.instance_file }, *([ { "delete" => Generated::TunnelFile.path_for(instance.tenant, instance.name) } ] if tunnel?), *AccessControl.new(instance).retire_files,
                *([ { "volumes" => { "name" => instance.name, "volumes" => kept_volumes } } ] if volumes.any?) ]
      change = ChangeRequest.propose!(root: instance.tenant, title: "Retire #{instance.name} in #{instance.tenant_label}", files:, actor:, kind: "retire")
      # The host the console pre-registered for this VM, if it did: the one host its Fleet Security run may retire (ADR 0015),
      # stored on the instance by the services apply that installed the agent (FLEET-AGENT-SERVICE).
      change.update!(fleet_host_id: instance.fleet_host_id)
      remove_access(actor)
      leave_rules(actor)
      change
    end
  end

  # A move of its data that main has and it hasn't (MOUNT-MOVE), when it can't be reached to finish or cancel it: an instance
  # that is broken can still be retired, and the dialog says first which disks the data may be on. nil otherwise.
  def unfinished_move
    return @unfinished_move if defined?(@unfinished_move)

    move = ChangeRequest.unfinished_move(instance)
    @unfinished_move = (move if move && !DataMoveHold.applying(instance.tenant, instance.name) && unreachable?(move))
  end

  # Its tenant (a new one) when it's placed there, whose file holds its rules.
  def rules_tenant = (defined?(@rules_tenant) ? @rules_tenant : (@rules_tenant = Tenant.placed?(instance) ? Tenant.by_key(instance.tenant)&.network_tenant : nil))

  # Its volumes, which a retire keeps, by name.
  def volume_names = volumes.map { _1["name"] }

  # The hostnames that stop working with its Cloudflare Tunnel.
  def tunnel_hostnames = tunnel? ? Array(InstanceService.for(instance).services.dig(ServiceCatalog::TUNNEL, "routes")).map { _1["hostname"] }.sort : []

  private

  # Off, or the last run that tried to sign in to it, a daily or hourly read or one of the move's, never got in.
  def unreachable?(move)
    return true unless instance.running?

    ours = [ move.id, move.superseded_by_id ].compact.map(&:to_s)
    runs = Run.where(root: instance.tenant, state: Run::FINISHED)
    last = runs.where(job_type: RebootBoard::READS).where("parameters->>'instance' = ?", instance.name).or(runs.where("parameters->>'change_request' IN (?)", ours)).order(:finished_at, :id).last
    last.present? && NEVER_IN.include?(Runs::Reach.problem(last))
  end

  # A sudo that asks for a password, or a full disk, is found on an instance that let the console in.
  NEVER_IN = (Runs::Reach::WORDS.keys - %i[sudo disk]).freeze

  def blocked_by_instance
    name = instance.name
    return block("#{name} is protected: it can't be retired. Unprotect it first (an audited change).", "Protected: can't be retired", lasting: true) if instance.protected
    return block("#{name} runs the console: retiring it would delete the console and its database.", "Runs this console: can't be retired", lasting: true) if MoveRequest.console_vm?(instance)
    return block_absent("#{name} is no longer in git: its file was already removed.", "retired") unless instance.in_git && instance.instance_file
    return block("Its file is hand-written: retire it in a pull request that removes #{instance.instance_file}.", "Managed by hand: can't be retired here", lasting: true) unless generated?
    # VOLUME-DISKS: its volumes are kept, in its volumes file; a disk its file doesn't declare would be deleted with it.
    return unless instance.disk_count.to_i > 1 + volumes.size

    block("#{name} has disks its file doesn't declare: retire it in a pull request.", "Has [disks] the console doesn't manage", :disks)
  end

  # TENANT-MOVE: a move holds its roots, and a retire before its tidy change would leave an import block for a VM gone.
  def blocked_by_change
    name = instance.name
    if (open = ChangeRequest.pending_volumes_file(instance.tenant, name))
      return block_open("Change ##{open.id} changes #{name}'s volumes file: finish it first.", open)
    end
    return block_open("#{name} already has a change waiting (##{pending_change.id}): finish it first.", pending_change) if pending_change
    # Its services file goes with it (Runs::ProposeJob#retire_services_file!), which one not merged yet would conflict
    # with. One merged that failed doesn't hold it up: an instance that is broken can still be retired.
    if (open = ChangeRequest.pending.find_by(target_path: Generated::ServicesFile.path_for(instance.tenant, name), merged_at: nil))
      return block_open("Change ##{open.id} changes #{name}'s services: finish it first.", open)
    end

    if (open = ChangeRequest.putting_online(instance).first)
      return block_open("Change ##{open.id} puts #{name} online: finish it first.", open)
    end

    (blocked_by_unfinished_move unless unfinished_move) || blocked_by_tidy
  end

  def blocked_by_access
    name = instance.name
    # Cloudflare Access (owner, 2026-12-17): its file is deleted in the retire, which an open change of it would conflict with.
    access = AccessControl.new(instance)
    return block_open("#{name}'s Cloudflare Access has a change waiting (##{access.pending_change.id}): finish it first.", access.pending_change) if access.pending_change
    return block_open(access.retire_refusal, access.retire_blocker) if access.retire_blocker
    if access.retire_files.size > 1 && AccessControl.bucket.blank?
      return block("Set up the State bucket in Settings, Integrations first: retiring #{name} rewrites its root's variables.tf for Cloudflare Access.", "Set up [the State bucket] first", :integrations)
    end
    # Its access file is removed beside the retire, which an open access change would leave behind (review R153-6).
    return block_open("#{name}'s access has a change waiting (##{pending_access.id}): finish it first, so its rules go with it.", pending_access) if pending_access

    blocked_by_rules
  end

  # ACCESS-PORTS: it leaves its tenant's rules in a change of the tenant's file, which an open one would conflict with;
  # an open migration of its tenant's files also deletes its own access file, which a retire deletes too.
  def blocked_by_rules
    name = instance.name
    open = pending_rules or return
    return block_open("Change ##{open.id} moves tenant #{rules_tenant.name}'s rules into its own file: retire #{name} once it's applied.", open) if open.kind == "access_migrate"
    return unless (TenantAccessRequest.held(rules_tenant.key).after.to_h["rules"].to_a + rules_losing).any? { |r| r["targets"].any? { _1["vm"] == name } } || RailOpenings.of(rules_tenant.key, name).any?

    block_open("Tenant #{rules_tenant.name}'s rules have a change waiting (##{open.id}) that #{name} is in: finish it first, so it leaves them with it.", open)
  end

  def pending_access
    return @pending_access if defined?(@pending_access)

    @pending_access = ChangeRequest.pending_access(instance)
  end

  # Its access file goes too (FR-6.3, AC-6.3): a change of the network project, opened beside the retire, since one
  # pull request plans one root. Grants in other instances' files that name it as a source stay, flagged on their
  # Access cards, as removing them is each of those instances' own change.
  def remove_access(actor)
    return if ChangeRequest.access_state(instance).nil?

    ChangeRequest.propose!(root: Tenants::Roots::NETWORK, title: "Remove #{instance.name}'s access (retired)", kind: "access",
                           files: [ { "delete" => Generated::AccessFile.path_for(instance.name) } ], actor:)
  end

  # Open, or failed and keeping its rules, which a new change of the file would drop.
  def pending_rules = rules_tenant && TenantAccessRequest.held(rules_tenant.key).change

  # The change of its tenant's file without it (ACCESS-PORTS): every target on it gone, a rule left with none removed,
  # and its ports no longer declared. Its exposures are deleted when the retire is applied (Runs::ApplyJob).
  def leave_rules(actor)
    return if rules_losing.empty? && openings_losing.empty?

    state = ChangeRequest.tenant_access_state(rules_tenant.key).deep_dup.except("moved")
    state["rules"] = state["rules"].filter_map { |rule| rule.merge("targets" => rule["targets"].reject { _1["vm"] == instance.name }).then { _1["targets"].empty? ? nil : _1 } }
    state["openings"] = state["openings"].to_a - openings_losing
    targeted = (state["rules"].flat_map { |rule| rule["targets"] } + state["openings"]).map { _1.values_at("vm", "port") }
    state["vms"] = state["vms"].filter_map do |vm, spec|
      ports = spec["ports"].select { |port, _| targeted.include?([ vm, port ]) }
      [ vm, spec.merge("ports" => ports) ] if ports.any?
    end.to_h
    file = Generated::TenantAccessFile.new(tenant: rules_tenant.key, state:, posture: rules_tenant.posture)
    files = file.empty? ? [ { "delete" => file.path } ] : [ { "tenant_access" => { "tenant" => rules_tenant.key, "state" => file.state } } ]
    ChangeRequest.propose!(root: Tenants::Roots::NETWORK, title: "Take #{instance.name} out of #{rules_tenant.name}'s rules (retired)", kind: "access", files:, actor:,
                           joined_from: { "operations" => [ "Take #{instance.name} out of the rules" ] }) # rules may join it at once
  end

  # Its volumes, as its file on main declares them (VOLUME-DISKS).
  def volumes = Array(ChangeRequest.generated_values(instance)&.fetch("volumes", nil))

  # Its volumes file after the retire: the volumes it holds already (an instance of this name retired before), then its
  # own, unattached, at the sizes their files declare.
  def kept_volumes
    held = Volume.unattached.where(tenant: instance.tenant, volumes_file: instance.name).order(:path).map(&:file_values)
    held + volumes.map { Generated::InstanceFile.volume_values(_1) }
  end

  def generated?
    @generated = ChangeRequest.generated_values(instance).present? unless defined?(@generated)
    @generated
  end

  def pending_change
    return @pending_change if defined?(@pending_change)

    @pending_change = ChangeRequest.pending_for(instance)
  end

  def reset_checks
    remove_instance_variable(:@unfinished_move) if defined?(@unfinished_move)
    remove_instance_variable(:@rules_tenant) if defined?(@rules_tenant)
    remove_instance_variable(:@pending_access) if defined?(@pending_access)
    remove_instance_variable(:@pending_change) if defined?(@pending_change)
    remove_instance_variable(:@generated) if defined?(@generated)
  end

  def retirable
    reason = refusal and errors.add(:base, reason)
  end
end

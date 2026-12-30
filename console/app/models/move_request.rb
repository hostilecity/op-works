# Move a VM into another tenant across Terraform states (TENANT-MOVE, FR-6.7, ADR 0023 point 5; mockup
# instance-move.html): offered on the instance's Settings tab with a target tenant picked, confirmed by typing its name
# (ConfirmsName). One change of kind move, in one commit, under one approval of three plans (the target's root, the
# source's, the network project's): the VM in the one module shape in the target's root with its import file, its
# services file moved, its source files deleted with a removed block, and its access file written as the target
# tenant's. The worker runs it in five steps (Runs::MoveWork). It replaces ADR 0021's in-place move, whose code is gone.
#
# Refused, with the reason in place of the button, at proposal and again at approval; the root checks run once more at
# merge. A static address is checked on the worker (Runs::ProposeJob#refuse_static!), which alone reaches vSphere.
class MoveRequest
  include ActiveModel::Model
  include BlocksSetting

  # What may still hold a moved VM's old address, which the console can't change (the move's page and its run say so).
  HOLDERS = [ "Fleet Security's host record (it follows when the agent next reports)", "SSH known_hosts on machines that reach it by address",
              "Kamal hosts, and the GitHub variables TRUSTED_PROXIES and IMAGE_BUILD_HTTP, if they name it" ].freeze
  # How the console's own VM moves: by hand, with the same files and steps (CONSOLE-MOVE-RUNBOOK, ConsoleMove).
  RUNBOOK = "docs/runbooks/move-console-to-tenant.md".freeze
  RUNBOOK_URL = "https://github.com/hostilecity/op-works/blob/main/#{RUNBOOK}".freeze
  # The disk's label after an import: vSphere's own, whatever the source's was (VM-ONE-SHAPE spike step 7, #239).
  IMPORTED_DISK_LABEL = "Hard disk 1".freeze
  # The values the target's file keeps from the source's: the same VM, without its image or cloud-init (imported, not
  # created), and with the static MAC address the console assigned (VOLUME-REBUILD), so its card changes only its port group.
  KEPT = %w[name num_cpus memory_mb disk_gb guest_id dns_zone dns_name fleet_agent disk_uuid mac_address].freeze

  # A tenant the select lists: its words, and why it can't be chosen (nil when it can).
  # rail: where it would go, one of several for a tenant that has them (ADR 0026).
  Target = Data.define(:tenant, :rail, :left, :reason) do
    def key = tenant.several_rails? ? rail.key : tenant.key

    def words = "#{tenant.name} · #{rail.posture}#{reason ? " (#{reason})" : " · #{left} #{left == 1 ? 'address' : 'addresses'} left"}"
  end

  attr_reader :instance, :target_key

  validate :movable

  # target: the target tenant's key, or of one with several rails that rail's, from the form's select (any string; only a current new tenant's is used). change:
  # the move itself, when it's checked again at approval, which its own open change and holds don't refuse. by_hand: the
  # console's own move, whose files ConsoleMove writes for the runbook: every refusal but the console's own applies.
  def initialize(instance:, target: nil, change: nil, by_hand: false)
    @instance = instance
    @target_key = target.presence&.to_s
    @target_key, @posture = @target_key.split("/", 2) if @target_key && !Tenants::Roots.legacy?(@target_key) && TenantRail::KEY.match?(@target_key)
    @change = change
    @by_hand = by_hand
    super()
  end

  # The VM the console itself runs on (config/console.yml console_vm), whose move is refused. Also its VM moved by hand
  # (ConsoleMove) while console_vm still names its old tenant, until the console.yml change is deployed.
  def self.console_vm?(instance)
    vm = Rails.configuration.x.console[:console_vm].to_h.transform_keys(&:to_s)
    return false unless vm["name"] == instance.name
    return true if vm["tenant"] == instance.tenant

    instance.id.present? && AuditEvent.exists?(action: Audit::Actions::MOVE_RECORDED_BY_HAND, target_type: "Instance", target_id: instance.id)
  end

  # The same by tenant (its key) and name, for a job, whose instance may be gone.
  def self.console_named?(tenant, name) = console_vm?(Instance.current.find_by(tenant:, name:) || Instance.new(tenant:, name:))

  def console_vm? = self.class.console_vm?(instance)

  # Every new tenant but its own, for the select: ready ones that have room can be chosen; legacy tenants never appear.
  def targets
    @targets ||= Tenant.current.networked.where.not(key: instance.tenant).order(:name).flat_map do |tenant|
      held = tenant.held_by
      tenant.all_rails.map do |rail|
        left = Tenants::VM_ADDRESSES - (tenant.several_rails? ? held.fetch(rail.posture, []).size : held.values.sum(&:size))
        reason = if !rail.ready? then rail.state.humanize(capitalize: false)
        elsif !tenant.root_written? then "not ready yet"
        elsif rail.held? then "free again at #{rail.held_until.utc.strftime('%H:%M')} UTC"
        elsif left <= 0 then "full"
        end
        Target.new(tenant:, rail:, left: [ left, 0 ].max, reason:)
      end
    end
  end

  # The tenant picked, when it's a current new tenant.
  def target = (@target ||= target_key && Tenant.current.networked.find_by(key: target_key))

  # The rail of it: the one picked, of several. One with the tenant's name is picked by that.
  def target_rail = target&.rail_for(@posture)

  # As the form's select has it.
  def target_choice = target&.several_rails? ? target_rail&.key : target_key

  def generated_values
    return @generated_values if defined?(@generated_values)

    @generated_values = ChangeRequest.generated_values(instance)
  end

  # Why it can't move at all, whatever the target, or nil. The Tenant card shows its short reason in place of Move
  # (SETTINGS-TAB); its message (refusal) is checked at proposal and at approval.
  def blocked
    blocked_by_rename || blocked_by_instance || blocked_by_services || blocked_by_own_tidy || blocked_by_cloudflare_access ||
      blocked_by_open([ instance.tenant, Tenants::Roots::NETWORK ]) || blocked_by_source || blocked_by_rules
  end

  # The same for the Tenant card, which also has no Move while no tenant can take the instance: a post is refused for the
  # tenant it names (target_blocked).
  def card_blocked
    own = blocked
    return own if own
    return block(nil, "[Create a tenant] to move it to", :new_tenant) if targets.empty?

    block(nil, "No [tenant] can take it now", :tenants) if targets.all?(&:reason)
  end

  # ACCESS-PORTS: its tenant's rules that target it, on main or in an open change. The move doesn't rewrite its tenant's
  # file yet, so they go first (the spec's Move card lists and removes them: a later step). Its exposed ports go with it.
  def rules_on_it
    tenant = placed? ? Tenant.by_key(instance.tenant)&.network_tenant : nil
    tenant ? TenantAccessRequest.held(tenant.key).then { [ _1.main, _1.after ] }.compact.flat_map { _1["rules"] }.uniq { _1["id"] }.select { |r| r["targets"].any? { _1["vm"] == instance.name } } : []
  end

  # Why it can't move into the target picked, or nil: the message, or with the few words the dialog shows (target_blocked).
  def target_refusal = target_blocked&.message

  def target_blocked
    return nil unless target_key

    name = instance.name
    tenant = Tenant.by_key(target_key)
    return block("#{name} can't move into #{Tenants::Roots.label(target_key)}: it's a legacy tenant, which takes no instances.", "A legacy tenant takes no instances") if tenant&.legacy?
    return block("#{name} can't move into #{target_key}: there's no such tenant.", "There is no such tenant") unless target
    return block("#{name} can't move into #{target.name}: it's already its tenant.", "It is in #{target.name} already") if target.key == instance.tenant
    return block("Choose which of #{target.name}'s rails #{name} goes onto.", "Choose a rail") unless target_rail
    return block("#{name} can't move onto #{target.name}'s #{target_rail.posture} rail: it is being dropped.", "[#{target.name}]'s #{target_rail.posture} rail is being dropped", [ :tenant, target.key ]) if target.ready? && target_rail.dropping?
    return block("#{name} can't move onto #{target.name}'s #{target_rail.posture} rail: it isn't ready.", "[#{target.name}]'s #{target_rail.posture} rail isn't ready yet", [ :tenant, target.key ]) if target.ready? && !target_rail.ready?
    if target_rail.held?
      return block("#{name} can't move onto #{target.name}'s #{target_rail.posture} rail: an instance left it just now. It is free again at #{target_rail.held_until.utc.strftime('%H:%M')} UTC.", "Try again at #{target_rail.held_until.utc.strftime('%H:%M')} UTC")
    end
    unless target.ready?
      return block("#{name} can't move into #{target.name}: its tenant is #{target.state.humanize(capitalize: false)}.", "[#{target.name}] isn't ready yet", [ :tenant, target.key ])
    end
    return block("#{name} can't move into #{target.name}: its root isn't written yet.", "[#{target.name}] isn't ready yet", [ :tenant, target.key ]) unless target.root_written?
    if (target.several_rails? ? target.held_by.fetch(target_rail.posture, []).size : target.vm_count) - (@change ? 1 : 0) >= Tenants::VM_ADDRESSES
      return block("#{name} can't move into #{target.name}: its tenant is full (#{Tenants::VM_ADDRESSES} instances).", "#{target.name} is full")
    end
    if Instance.exists?(tenant: target.key, name:) || ChangeRequest.pending.where.not(id: @change&.id).exists?(target_path: Generated::Writer.path_for(target.key, name))
      return block("An instance named #{name} is already in tenant #{target.name}'s records: a move keeps its name, so it can't go there.", "#{target.name} already has an instance named #{name}")
    end

    blocked_by_open([ target.key ]) || blocked_by_posture || blocked_by_target_rules || blocked_by_exposed
  end

  # Its own egress (its access file's), which becomes the target tenant's.
  def egress = access_before&.fetch("egress", nil).to_a

  # Its current address, which the move replaces.
  def old_address = instance.ipv4

  # The legacy /24 it's on, as main's file says, or nil when no plan has read it.
  def legacy_network = self.class.network_of(instance)

  def self.network_of(vm) = ChangeRequest.generated_values(vm)&.fetch("network", nil) || vm.network

  # Whether it's on its source tenant's network now (a new tenant's VM, or a mapped ADR 0021 tenant's).
  def placed? = Tenant.placed?(instance)

  # What stops reaching it the way it does now: grants on it from its own legacy /24, never enforced since that traffic
  # never crossed OPNsense, and the VMs it shares that /24 or its tenant with. A warning: [grant exposures, VM names].
  def same_network
    others = Instance.current.where.not(id: instance.id).order(:name)
    if placed?
      keys = Tenant.by_key(instance.tenant)&.network_tenant&.placement_keys.to_a
      return [ [], Tenant.placed_among(others.where(tenant: keys)).map(&:name) ]
    end
    return [ [], [] ] unless legacy_network

    grants = access_before&.fetch("grants", nil).to_a.select { _1["from"] == "network" && _1["source"] == legacy_network }.map { _1["exposure"] }
    neighbours = others.select { self.class.network_of(_1) == legacy_network && !Tenant.placed?(_1) }.map(&:name)
    [ grants.uniq, neighbours ]
  end

  # Grants from its current tenant on other VMs, which no longer cover it once it moves (a new tenant's VM only).
  def grants_from_source
    files = ChangeRequest.access_states.filter_map do |name, states|
      name if name != instance.name && states.any? { |state| state["grants"].to_a.any? { _1["from"] == "tenant" && TenantRail.tenant_of(_1["source"]) == instance.tenant } }
    end
    # And other tenants' rules from it (ACCESS-PORTS).
    files.sort + ChangeRequest.tenant_access_states.filter_map do |key, states|
      "tenant #{key}'s rules" if key != instance.tenant && states.any? { |state| state["rules"].any? { _1["from"] == "tenant" && TenantRail.tenant_of(_1["source"]) == instance.tenant } }
    end.sort
  end

  # Egress its current tenant loses: what its access file holds for the tenant (RetireRequest#tenant_egress).
  def egress_lost = RetireRequest.new(instance:).tenant_egress

  # [egress the target gains, egress it already has]: a tenant's egress is one rule for all its VMs (owner, 2026-12-13:
  # a warning, not a refusal).
  def target_egress
    return [ [], [] ] unless target

    held = self.class.tenant_egress_of(target, except: instance).map(&:last)
    egress.partition { |e| held.none? { _1.values_at("alias", "ports", "protocol") == e.values_at("alias", "ports", "protocol") } }
  end

  # The egress of a tenant's VMs' own access files (before its migration, ACCESS-PORTS) but except's, on main or in
  # their open changes: [[vm, egress]]. A tenant whose rules are in its own file holds its egress there.
  def self.tenant_egress_of(tenant, except:)
    states = ChangeRequest.access_states
    Tenant.placed_among(Instance.current.where(tenant: tenant&.placement_keys.to_a).where.not(id: except.id).order(:name))
          .flat_map { |vm| states[vm.name].flat_map { Array(_1["egress"]) }.uniq { _1.values_at("alias", "ports", "protocol") }.map { [ vm, _1 ] } }
  end

  # Whether it loses HTTP and HTTPS out by moving (ADR 0024): the target is protected or private, which reach out by rule
  # only, and it isn't in such a tenant already. A warning, not a refusal: its outbound rules go first.
  def web_egress_warning
    return nil if target_rail.nil? || AccessPosture.web_egress?(target_rail.posture)
    return nil if placed? && !AccessPosture.web_egress?(Tenant.by_key(instance.tenant)&.network_tenant&.then { _1.rail_of(instance) || _1.rail }&.posture)

    "#{target.name} is #{target_rail.posture}: no HTTP/HTTPS out; add its outbound rules first."
  end

  # The VMs already in the target, which gain its egress.
  def target_vms = target ? Tenant.placed_among(Instance.current.where(tenant: target.placement_keys).where.not(id: instance.id).order(:name)).map(&:name) : []

  # Its access file as main has it, and as the move writes it: the target tenant's egress (leaving out what another of
  # its VMs holds), the grants it keeps. nil when it has none.
  def access_before = (defined?(@access_before) ? @access_before : (@access_before = ChangeRequest.access_state(instance)))

  def access_after
    return nil unless access_before && target

    gains, = target_egress
    state = access_before.merge("network" => Generated::InstanceFile::TENANT, "tenant" => target.key, "egress" => gains)
    Generated::AccessFile.new(name: instance.name, state:, posture: target.posture).state
  end

  # Its services file on main (Runs::ServicesSync), or nil.
  def services = (defined?(@services) ? @services : (@services = InstanceService.for(instance)))

  def services_file? = services&.state == "generated"

  # The target's file, in the one shape: the source's values, without an image, on the tenant's port group, with the
  # import's disk label.
  def target_values = generated_values.slice(*KEPT).merge("network" => Generated::InstanceFile::TENANT, "disk_label" => IMPORTED_DISK_LABEL, **(target_rail.long_key? ? { "rail" => target_rail.posture } : {}))

  def files
    name = instance.name
    after = access_after
    [ { "write" => target_values }, { "import" => { "name" => name } },
      ({ "services" => { "name" => name } } if services_file?),
      { "delete" => instance.instance_file },
      ({ "delete" => Generated::ServicesFile.path_for(instance.tenant, name) } if services_file?),
      { "removed" => { "name" => name } },
      ({ "access" => { "name" => name, "state" => after } } if after && after != access_before) ].compact
  end

  # Under the request lock, checked again there, like requests and resizes.
  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      ChangeRequest.propose!(root: target.key, source_root: instance.tenant, kind: "move", title: "Move #{instance.name} into tenant #{target.name}", actor:,
                             files:, move_restore: { "source" => generated_values, "access" => access_before },
                             audit: { "from" => instance.tenant, "to" => target.key, "address" => old_address.to_s })
    end
  end

  private

  def blocked_by_instance
    name = instance.name
    if console_vm? && !@by_hand
      message = "#{name} runs the console's worker, which a move would cut off mid-run: the owner moves it by hand with the runbook, with the same files and steps."
      return block(message, "Runs this console: [move it by hand]", RUNBOOK_URL, lasting: true)
    end
    return block_absent("#{name} isn't created yet: it moves once main is applied.", "moved") unless instance.in_state && instance.instance_file
    return blocked_by_backup if blocked_by_backup # VOLUME-REBUILD: its backup holds the instance
    return block("#{name} is powered off: start it first, since the move waits for its new address.", "Powered off: start it first") unless instance.running?
    unless generated_values
      return block("#{instance.instance_file} is hand-written: convert it to the generated form first, in a pull request whose plan shows no changes, then move #{name}.", "Managed by hand: can't be moved here", lasting: true)
    end
    return block("Its disk label isn't known yet: refresh, then move #{name}.", "Refresh first: its disk isn't read yet") unless generated_values.key?("disk_label") # from before VM-ONE-SHAPE

    block("#{name} owns volumes, which don't move with it yet.", "Can't move with [volumes]", :disks) if instance.disk_count.to_i > 1
  end

  def blocked_by_services
    name = instance.name
    return block("#{name}'s services file was edited by hand, so the console can't move it: convert it first.", "Its [services] are managed by hand", :services) if services&.state == "edited"
    return unless services&.services.to_h.key?(ServiceCatalog::TUNNEL)

    # CLOUDFLARE-TUNNEL-SERVICE: its tunnel is Terraform in its tenant's root, which a move doesn't carry.
    block("Cloudflare Tunnel is on #{name}: remove Cloudflare Tunnel first (from its Tunnel tab), then install it again in the new tenant.", "Remove [Cloudflare Tunnel] first", :tunnel)
  end

  def blocked_by_own_tidy
    tidy = ChangeRequest.pending_tidy_for(instance.name) or return
    block("The tidy change of #{tidy.move_change_request_id ? "move ##{tidy.move_change_request_id}" : "the console's move by hand"} (##{tidy.id}) is still open: apply it first.", "[Finish its move] first", tidy)
  end

  # What a rename has left is done in the tenant it was renamed in (INSTANCE-RENAME).
  def blocked_by_rename
    rename = ChangeRequest.where(kind: "rename", root: instance.tenant, state: "applied").order(:id).select(&:rename_left?).find { _1.instance_name == instance.name } or return
    block("#{instance.name}'s rename isn't finished (change ##{rename.id}): finish it first.", "[Finish its rename] first", rename)
  end

  # Cloudflare Access is generated in its tenant's root and doesn't move with it (owner, 2026-12-17).
  def blocked_by_cloudflare_access
    access = AccessControl.new(instance)
    return unless access.installed? || access.pending_change

    block("Remove Cloudflare Access first.", "Remove [Cloudflare Access] first", access.installed? ? :access_control : access.pending_change)
  end

  # An open change on any of these roots, or a move holding one (ADR 0023 point 5, "Holds").
  def blocked_by_open(keys)
    held = blocked_by_hold(keys, except: @change&.id)
    return held if held

    open = ChangeRequest.open_on(keys, except: @change&.id).first or return nil
    where = keys.find { open.planned_roots.include?(_1) } || keys.first
    block_open("Change ##{open.id} is open on #{Tenants::Roots.system?(where) ? "the #{where} project" : "tenant #{Tenants::Roots.label(where)}"}: finish it first.", open)
  end

  # Grants on other VMs from it: rules that match its address, which would stop matching once it moves, and which no
  # change rewrites, since each is another VM's.
  def blocked_by_source
    vms = ChangeRequest.access_states.filter_map do |name, states|
      name if name != instance.name && states.any? { |state| state["grants"].to_a.any? { _1["from"] == "instance" && _1["source"] == instance.name } }
    end
    # And tenants' rules from it (ACCESS-PORTS).
    tenants = ChangeRequest.tenant_access_states.filter_map do |key, states|
      key if states.any? { |state| state["rules"].any? { _1["from"] == "instance" && _1["source"] == instance.name } }
    end
    return nil if vms.empty? && tenants.empty?

    granting = (vms + tenants.map { "tenant #{_1}'s rules" }).sort
    on = vms.any? ? Instance.current.find_by(name: vms.min)&.tenant || instance.tenant : tenants.min
    first, *rest = vms.sort + tenants.sort
    message = "#{instance.name} is the source of grants on #{granting.to_sentence}, rules that match its current address and would stop once it moves: " \
              "grant from its new tenant on each, revoke these, then move it."
    short = "Remove its access to [#{first}]#{" and #{rest.to_sentence}" if rest.any?} first"
    block(message, short, [ :access, on ])
  end

  # Rules of its tenant that target it (rules_on_it), which would follow its old address.
  def blocked_by_rules
    tenant = placed? ? Tenant.by_key(instance.tenant)&.network_tenant : nil
    if tenant&.several_rails? && RailOpenings.of(tenant.key, instance.name).any?
      return block("#{instance.name}'s exposed ports are open to another of #{tenant.name}'s rails: stop exposing them, then move it.", "Stop exposing its [ports] first", :network)
    end

    rules = rules_on_it
    return nil if rules.empty?

    message = "#{rules.map { "#{TenantAccessRequest.source_label(_1)}'s rule" }.to_sentence.upcase_first} #{rules.one? ? 'targets' : 'target'} #{instance.name}: take it out of #{rules.one? ? 'that rule' : 'them'} on its tenant's Network tab, then move it."
    block(message, "Take it out of its tenant's [access rules] first", [ :access, instance.tenant ])
  end

  # A VM with its own access file moving into a tenant whose rules are in the tenant's file (ACCESS-PORTS): the move
  # would write an access file of its own there. Its rules go into the tenant's by hand first (a later step converts them).
  def blocked_by_target_rules
    return nil unless access_before && (target.railed? || ChangeRequest.tenant_access_state(target.key) || ChangeRequest.pending_tenant_access(target.key))

    message = "#{instance.name} has an access file of its own, which a move into tenant #{target.name}, whose rules are in the tenant's file, can't carry yet."
    block(message, "#{target.name} can't take its access rules yet")
  end

  # A port that it exposes would open to the rail in front the moment it is there, with nothing that lists it (RailOpenings).
  def blocked_by_exposed
    front = RailOpenings.new(target).front_of(target_rail)
    names = front ? instance.port_exposures.order(:name).pluck(:name) : []
    return if names.empty?

    block("#{instance.name} exposes #{names.to_sentence}, which #{target.name}'s #{front.posture} rail would reach: stop exposing #{names.one? ? 'it' : 'them'} first, and expose #{names.one? ? 'it' : 'them'} again once it has moved.",
          "Stop exposing its [ports] first", :network)
  end

  # Grants on it the target's posture doesn't take (AccessPosture, ADR 0024: a protected tenant none from the internet,
  # a private one only grants from protected tenants).
  def blocked_by_posture
    refused = AccessPosture.refused(target_rail.posture, access_before&.fetch("grants", nil).to_a)
    return nil if refused.empty?

    named = refused.map { |g| "#{g['exposure']} from #{g['from'] == 'internet' ? 'the internet' : "#{g['from']} #{g['source']}"}" }.uniq
    message = "Tenant #{target.name} is #{target_rail.posture}, which #{AccessPosture.limit(target_rail.posture)}: revoke #{named.to_sentence} on the Network tab first."
    block(message, "#{target.name} is #{target_rail.posture}: remove [access to #{named.to_sentence}] first", [ :access, instance.tenant ])
  end

  def reset_checks
    %i[@generated_values @access_before @services @targets].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
    @target = nil
  end

  def movable
    reason = refusal || (target_key ? target_refusal : "Choose a tenant to move #{instance.name} into.") and errors.add(:base, reason)
  end
end

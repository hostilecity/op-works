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

  # What may still hold a moved VM's old address, which the console can't change (the move's page and its run say so).
  HOLDERS = [ "fleet-cmdb's host record (it follows when the agent next reports)", "SSH known_hosts on machines that reach it by address",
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
  Target = Data.define(:tenant, :left, :reason) do
    def words = "#{tenant.name}: #{tenant.posture}, #{tenant.cidr}, #{left} #{left == 1 ? 'address' : 'addresses'} left#{" (#{reason})" if reason}"
  end

  attr_reader :instance, :target_key

  validate :movable

  # target: the target tenant's key, from the form's select (any string; only a current new tenant's is used). change:
  # the move itself, when it's checked again at approval, which its own open change and holds don't refuse. by_hand: the
  # console's own move, whose files ConsoleMove writes for the runbook: every refusal but the console's own applies.
  def initialize(instance:, target: nil, change: nil, by_hand: false)
    @instance = instance
    @target_key = target.presence&.to_s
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

  def console_vm? = self.class.console_vm?(instance)

  # Every new tenant but its own, for the select: ready ones that have room can be chosen; legacy tenants never appear.
  def targets
    @targets ||= Tenant.current.networked.where.not(key: instance.tenant).order(:name).map do |tenant|
      left = Tenants::VM_ADDRESSES - tenant.vm_count
      reason = if !tenant.ready? then tenant.state.humanize(capitalize: false)
      elsif !tenant.root_written? then "its root isn't written yet"
      elsif left <= 0 then "full"
      end
      Target.new(tenant:, left: [ left, 0 ].max, reason:)
    end
  end

  # The tenant picked, when it's a current new tenant.
  def target = (@target ||= target_key && Tenant.current.networked.find_by(key: target_key))

  def generated_values
    return @generated_values if defined?(@generated_values)

    @generated_values = ChangeRequest.generated_values(instance)
  end

  # Why it can't move at all, whatever the target, or nil. Shown in place of the form.
  def refusal
    name = instance.name
    if console_vm? && !@by_hand
      return "#{name} runs the console's worker, which a move would cut off mid-run: the owner moves it by hand with the runbook, with the same files and steps."
    end
    return "#{name} isn't created yet: it moves once main is applied." unless instance.in_state && instance.instance_file
    return RebuildRequest.hold_refusal(instance) if RebuildRequest.hold_refusal(instance) # VOLUME-REBUILD: its backup holds the instance
    return "#{name} is powered off: start it first, since the move waits for its new address." unless instance.running?
    return "#{instance.instance_file} is hand-written: convert it to the generated form first, in a pull request whose plan shows no changes, then move #{name}." unless generated_values
    return "Its disk label isn't known yet: refresh, then move #{name}." unless generated_values.key?("disk_label") # from before VM-ONE-SHAPE
    return "#{name} owns volumes, which don't move with it yet." if instance.disk_count.to_i > 1
    return "#{name}'s services file was edited by hand, so the console can't move it: convert it first." if services&.state == "edited"
    # CLOUDFLARE-TUNNEL-SERVICE: its tunnel is Terraform in its tenant's root, which a move doesn't carry.
    return "Cloudflare Tunnel is on #{name}: remove Cloudflare Tunnel first (from its Tunnel tab), then install it again in the new tenant." if services&.services.to_h.key?(ServiceCatalog::TUNNEL)
    if (tidy = ChangeRequest.pending_tidy_for(name))
      return "The tidy change of #{tidy.move_change_request_id ? "move ##{tidy.move_change_request_id}" : "the console's move by hand"} (##{tidy.id}) is still open: apply it first."
    end

    # Cloudflare Access is generated in its tenant's root and doesn't move with it (owner, 2026-12-17).
    access = AccessControl.new(instance)
    return "Remove Cloudflare Access first." if access.installed? || access.pending_change

    open_refusal([ instance.tenant, Tenants::Roots::NETWORK ]) || source_refusal || rules_refusal
  end

  # ACCESS-PORTS: its tenant's rules that target it, on main or in an open change. The move doesn't rewrite its tenant's
  # file yet, so they go first (the spec's Move card lists and removes them: a later step). Its exposed ports go with it.
  def rules_on_it
    tenant = placed? ? Tenant.by_key(instance.tenant)&.network_tenant : nil
    tenant ? TenantAccessRequest.held(tenant.key).then { [ _1.main, _1.after ] }.compact.flat_map { _1["rules"] }.uniq { _1["id"] }.select { |r| r["targets"].any? { _1["vm"] == instance.name } } : []
  end

  # Why it can't move into the target picked, or nil.
  def target_refusal
    return nil unless target_key

    name = instance.name
    tenant = Tenant.by_key(target_key)
    return "#{name} can't move into #{Tenants::Roots.label(target_key)}: it's a legacy tenant, which takes no instances." if tenant&.legacy?
    return "#{name} can't move into #{target_key}: there's no such tenant." unless target
    return "#{name} can't move into #{target.name}: it's already its tenant." if target.key == instance.tenant
    return "#{name} can't move into #{target.name}: its tenant is #{target.state.humanize(capitalize: false)}." unless target.ready?
    return "#{name} can't move into #{target.name}: its root isn't written yet." unless target.root_written?
    return "#{name} can't move into #{target.name}: its tenant is full (#{Tenants::VM_ADDRESSES} instances)." if target.vm_count - (@change ? 1 : 0) >= Tenants::VM_ADDRESSES
    if Instance.exists?(tenant: target.key, name:) || ChangeRequest.pending.where.not(id: @change&.id).exists?(target_path: Generated::Writer.path_for(target.key, name))
      return "An instance named #{name} is already in tenant #{target.name}'s records: a move keeps its name, so it can't go there."
    end

    open_refusal([ target.key ]) || posture_refusal || rules_target_refusal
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
      name if name != instance.name && states.any? { |state| state["grants"].to_a.any? { _1["from"] == "tenant" && _1["source"] == instance.tenant } }
    end
    # And other tenants' rules from it (ACCESS-PORTS).
    files.sort + ChangeRequest.tenant_access_states.filter_map do |key, states|
      "tenant #{key}'s rules" if key != instance.tenant && states.any? { |state| state["rules"].any? { _1["from"] == "tenant" && _1["source"] == instance.tenant } }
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
    return nil if target.nil? || AccessPosture.web_egress?(target.posture)
    return nil if placed? && !AccessPosture.web_egress?(Tenant.by_key(instance.tenant)&.network_tenant&.posture)

    "#{target.name} is #{target.posture}: no HTTP/HTTPS out; add its outbound rules first."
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
  def target_values = generated_values.slice(*KEPT).merge("network" => Generated::InstanceFile::TENANT, "disk_label" => IMPORTED_DISK_LABEL)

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

  # An open change on any of these roots, or a move holding one (ADR 0023 point 5, "Holds").
  def open_refusal(keys)
    held = ChangeRequest.hold_refusal(keys, except: @change&.id)
    return held if held

    open = ChangeRequest.open_on(keys, except: @change&.id).first or return nil
    where = keys.find { open.roots.include?(_1) } || keys.first
    "Change ##{open.id} is open on #{Tenants::Roots.system?(where) ? "the #{where} project" : "tenant #{Tenants::Roots.label(where)}"}: finish it first."
  end

  # Grants on other VMs from it: rules that match its address, which would stop matching once it moves, and which no
  # change rewrites, since each is another VM's.
  def source_refusal
    granting = ChangeRequest.access_states.filter_map do |name, states|
      name if name != instance.name && states.any? { |state| state["grants"].to_a.any? { _1["from"] == "instance" && _1["source"] == instance.name } }
    end
    # And tenants' rules from it (ACCESS-PORTS).
    granting += ChangeRequest.tenant_access_states.filter_map do |key, states|
      "tenant #{key}'s rules" if states.any? { |state| state["rules"].any? { _1["from"] == "instance" && _1["source"] == instance.name } }
    end
    return nil if granting.empty?

    "#{instance.name} is the source of grants on #{granting.sort.to_sentence}, rules that match its current address and would stop once it moves: " \
      "grant from its new tenant on each, revoke these, then move it."
  end

  # Rules of its tenant that target it (rules_on_it), which would follow its old address.
  def rules_refusal
    rules = rules_on_it
    return nil if rules.empty?

    "#{rules.map { "#{TenantAccessRequest.source_label(_1)}'s rule" }.to_sentence.upcase_first} #{rules.one? ? 'targets' : 'target'} #{instance.name}: take it out of #{rules.one? ? 'that rule' : 'them'} on its tenant's Access tab, then move it."
  end

  # A VM with its own access file moving into a tenant whose rules are in the tenant's file (ACCESS-PORTS): the move
  # would write an access file of its own there. Its rules go into the tenant's by hand first (a later step converts them).
  def rules_target_refusal
    return nil unless access_before && (ChangeRequest.tenant_access_state(target.key) || ChangeRequest.pending_tenant_access(target.key))

    "#{instance.name} has an access file of its own, which a move into tenant #{target.name}, whose rules are in the tenant's file, can't carry yet."
  end

  # Grants on it the target's posture doesn't take (AccessPosture, ADR 0024: a protected tenant none from the internet,
  # a private one only grants from protected tenants).
  def posture_refusal
    refused = AccessPosture.refused(target.posture, access_before&.fetch("grants", nil).to_a)
    return nil if refused.empty?

    named = refused.map { |g| "#{g['exposure']} from #{g['from'] == 'internet' ? 'the internet' : "#{g['from']} #{g['source']}"}" }.uniq
    "Tenant #{target.name} is #{target.posture}, which #{AccessPosture.limit(target.posture)}: revoke #{named.to_sentence} on the Access tab first."
  end

  def reset_checks
    %i[@generated_values @access_before @services @targets].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
    @target = nil
  end

  def movable
    reason = refusal || (target_key ? target_refusal : "Choose a tenant to move #{instance.name} into.") and errors.add(:base, reason)
  end
end

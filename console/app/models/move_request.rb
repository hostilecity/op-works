# Move a VM onto the port group of the new tenant of its legacy tenant's name (ACCESS-SEGMENTS, ADR 0021 section 4;
# mockup instance-v2-settings.html, Move to tenant): the in-place move ADR 0021 had, for a legacy tenant whose project had
# an ADR 0021 tenant that TENANT-RENAME mapped. A change of its legacy tenant's root, approved like a request, once its
# name is typed (ConfirmsName). Its generated file is written again with network tenant. Refused until that tenant's VM
# root is written (ADR 0023 point 7); TENANT-MOVE replaces it with the cross-state move. A hand-written file is converted to the generated form first, in a pull request
# whose plan shows no changes (owner, 2026-12-12): the console never edits one (ADR 0004). The apply changes the card in
# place, restarts the guest, waits for its tenant address and applies its new DNS record (Runs::ApplyJob).
#
# The console's own VM is refused: it runs the worker that would apply the move, and the change would cut that run off
# from ESXi, OPNsense, GitHub and the state bucket mid-apply. The owner moves it by hand, last, with the runbook
# (RUNBOOK; owner, 2026-12-12).
class MoveRequest
  include ActiveModel::Model

  # What may still hold a moved VM's old address, which the console can't change (the move's page and its run say so).
  HOLDERS = [ "fleet-cmdb's host record", "SSH known_hosts on machines that reach it by address",
              "Kamal hosts, and the GitHub variables TRUSTED_PROXIES and IMAGE_BUILD_HTTP, if they name it" ].freeze
  # How the console's own VM moves (ADR 0021 section 4).
  RUNBOOK = "docs/runbooks/move-console-to-tenant.md".freeze
  RUNBOOK_URL = "https://github.com/hostilecity/op-works/blob/main/#{RUNBOOK}".freeze

  attr_reader :instance

  validate :movable

  def initialize(instance:)
    @instance = instance
    super()
  end

  # The VM the console itself runs on (config/console.yml console_vm), whose move is refused.
  def self.console_vm?(instance)
    vm = Rails.configuration.x.console[:console_vm].to_h.transform_keys(&:to_s)
    vm["tenant"] == instance.tenant && vm["name"] == instance.name
  end

  # The tenant whose port group it moves onto: the new tenant of its legacy tenant's name, if there is one.
  def tenant = (@tenant ||= Tenant.by_key(instance.tenant)&.network_tenant)

  # Whether its legacy root still passes the tenant its port group: only while VMs of its are on that tenant's network
  # already, the exception of ADR 0023 point 1 (a mapped ADR 0021 tenant). TENANT-CREATE's hand edit took the lookup out
  # of every other legacy root, so a VM written there with network tenant would have no port group. The web app has no
  # checkout to read the root's providers.tf, so this judges by the VMs; the propose run reads main's providers.tf
  # (Runs::ProposeJob#refuse_lookup_gone!, Tenants::Roots.passes_port_group?) before anything is pushed.
  def lookup_kept? = Tenant.placed_among(Instance.current.where(tenant: instance.tenant)).any?

  # Already in its tenant, as main has it.
  def moved? = Tenant.placed?(instance)

  def console_vm? = self.class.console_vm?(instance)

  def generated_values
    return @generated_values if defined?(@generated_values)

    @generated_values = ChangeRequest.generated_values(instance)
  end

  # Why it can't move here, or nil. Shown in place of the button.
  def refusal
    return "#{instance.name} is on tenant #{tenant&.name || Tenants::Roots.name_of(instance.tenant)}'s network." if moved?
    return "#{instance.name} moves out of #{instance.tenant_label} into a new tenant with TENANT-MOVE: no new tenant holds this legacy tenant's VMs yet." unless tenant
    unless lookup_kept?
      return "#{instance.tenant_label}'s root no longer looks up tenant #{tenant.name}'s port group (TENANT-CREATE's hand edit), so #{instance.name} moves into a new tenant with TENANT-MOVE."
    end
    return "Tenant #{tenant.name} isn't ready yet (#{tenant.state.humanize(capitalize: false)}): move #{instance.name} once it is." unless tenant.ready?
    return "Tenant #{tenant.name}'s VM root isn't written yet: no VM moves into it until it is." unless tenant.root_written?
    return "#{instance.name} isn't created yet: it moves once main is applied." unless instance.in_state && instance.instance_file
    return "#{instance.name} runs the console's worker, which a move would cut off mid-run: the owner moves it by hand, last, with the runbook." if console_vm?
    unless generated_values
      return "#{instance.instance_file} is hand-written: convert it to the generated form first, in a pull request whose plan shows no changes, then move #{instance.name} here."
    end
    return "Its disk label isn't known yet: refresh, then move #{instance.name}." unless generated_values.key?("disk_label") # from before VM-ONE-SHAPE
    return "#{instance.name} already has a change waiting (##{pending_change.id}): finish it first." if pending_change
    return "#{instance.name}'s access has a change waiting (##{pending_access.id}): finish it first." if pending_access

    access_refusal || ("Tenant #{tenant.name} is full: its /28 has room for #{Tenants::VM_ADDRESSES} VMs." if tenant.full?)
  end

  # Its own egress, which follows it onto its tenant (AccessRequest.follow_move!).
  def egress = ChangeRequest.access_state(instance)&.fetch("egress", nil).to_a

  # Its current address, which the move replaces.
  def old_address = instance.ipv4

  # The legacy /24 it's on, as main's file says, or nil when no plan has read it.
  def legacy_network = self.class.network_of(instance)

  def self.network_of(vm) = ChangeRequest.generated_values(vm)&.fetch("network", nil) || vm.network

  # What stops reaching it the way it does now (review of #229): grants on it from its own legacy /24, never enforced
  # since that traffic never crossed OPNsense, and the VMs it shares that /24 with, which reach it directly. Once it
  # moves, both cross OPNsense and need a grant that covers them. A warning, not a refusal: [grant exposures, VM names].
  def same_network
    return [ [], [] ] unless legacy_network

    grants = ChangeRequest.access_state(instance)&.fetch("grants", nil).to_a.select { _1["from"] == "network" && _1["source"] == legacy_network }.map { _1["exposure"] }
    neighbours = Instance.current.where.not(id: instance.id).order(:name).select { self.class.network_of(_1) == legacy_network && !Tenant.placed?(_1) }.map(&:name)
    [ grants.uniq, neighbours ]
  end

  # Under the request lock, checked again there, like requests and resizes.
  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      ChangeRequest.propose!(root: instance.tenant, title: "Move #{instance.name} onto tenant #{tenant.name}'s network", actor:, kind: "move",
                             files: [ { "write" => generated_values.merge("network" => Generated::InstanceFile::TENANT) } ],
                             audit: { "from" => old_address.to_s, "tenant" => tenant.cidr })
    end
  end

  private

  def pending_change
    return @pending_change if defined?(@pending_change)

    @pending_change = ChangeRequest.pending_for(instance)
  end

  def pending_access
    return @pending_access if defined?(@pending_access)

    @pending_access = ChangeRequest.pending_access(instance)
  end

  # Grants on it its tenant's posture doesn't take (ADR 0021 section 2: a protected tenant none from the internet, a
  # private one none at all), which the move would carry into the tenant; and grants from it on other VMs: rules that
  # match its legacy address (modules/access), which would stop matching once it
  # moves, and which no change rewrites, since each is another VM's. Its own egress follows it: after the move the worker
  # writes its access file as its tenant's (AccessRequest.follow_move!). Grants to it follow its DNS name.
  def access_refusal
    accepted = AccessRequest.accepted_by(tenant.posture)
    refused = ChangeRequest.access_state(instance)&.fetch("grants", nil).to_a.reject { accepted.include?(_1["from"]) }
    if refused.any?
      named = refused.map { |g| "#{g['exposure']} from #{g['from'] == 'internet' ? 'the internet' : "#{g['from']} #{g['source']}"}" }.uniq
      return "Tenant #{tenant.name} is #{tenant.posture}, which takes no #{tenant.posture == 'private' ? 'grants' : 'grants from the internet'}: " \
             "revoke #{named.to_sentence} on the Access tab first."
    end

    granting = ChangeRequest.access_states.filter_map do |name, states|
      name if name != instance.name && states.any? { |state| state["grants"].to_a.any? { _1["from"] == "instance" && _1["source"] == instance.name } }
    end
    return nil if granting.empty?

    "#{instance.name} is the source of grants on #{granting.sort.to_sentence}, rules that match its legacy address and would stop once it moves: " \
      "grant from tenant #{tenant.name} on each, revoke these, then move it."
  end

  def reset_checks
    %i[@pending_change @pending_access @generated_values].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
    @tenant = nil
  end

  def movable
    reason = refusal and errors.add(:base, reason)
  end
end

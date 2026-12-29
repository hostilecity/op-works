# Delete a tenant (ACCESS-SEGMENTS part 5, ADR 0021 section 5, "Deleting"), from any state: a ready tenant, one stuck in
# the fallback (Cancel), or a row left creating by a change 1 that failed after its merge, was rejected, or failed
# unmerged in a way Tenant.release! didn't cover (Clear). Confirmed by typing the tenant's name (ConfirmsName).
#
# Refused while anything still uses the tenant: a VM in it, or a request or move on its way there; its deploy key still on an instance that moved; its root being written
# (Write its root, TENANT-CREATE); an access file that
# names it (a VM in it, or a grant from it), on main or in an open change, since those files read its alias and
# interface from modules/tenant; another tenant being created or deleted, an open change of the tenants file, or a run
# assigning or unassigning an interface (one tenant at a time). A tenant change merged and stuck (failed after its
# merge) is superseded: the deletion writes the tenants file again from main.
#
# Then Tenant#advance_deletion! takes the steps main still needs, in this order:
#   drop:     a change of the network project taking out its interface: its rules, Kea subnet and alias go;
#   unassign: a worker run unassigning its interface in OPNsense (unlock, del_item, reconfigure) and taking it out of
#             Kea's interfaces (Runs::TenantUnassignJob);
#   remove:   a change taking the tenant out of the file: its VLAN device (network project), then its port group (host
#             root), under one approval;
# and the row goes, freeing its VLAN ID and /28. A tenant main never held is cleared at once, and its changes' pull
# requests still open on GitHub are closed by a worker run.
class TenantDeletion
  include ActiveModel::Model

  attr_reader :tenant

  # The deletion's own changes, never superseded: once one is merged, main already says what it removes (review of #232).
  DELETION_STEPS = %w[drop remove].freeze

  validate :deletable

  def initialize(tenant:)
    @tenant = tenant
    super()
  end

  # What the deletion will do from here, for the card: :drop, :unassign, :remove or :clear.
  def next_step = tenant.deletion_step

  # What stops one that began, or the clearing of one that didn't get made, as [ words, why ], or nil when it can go on.
  def waits
    why = refusal or return
    return [ "Waiting for tenant #{busy.name}", why ] if waits_for_other?

    [ "Can't #{tenant.state == "deleting" ? "go on deleting" : "clear"} it yet", why ]
  end

  # Whether all it waits for is another tenant being made or deleted.
  def waits_for_other? = !busy.nil? && refusal == busy_refusal

  # Whether that one goes on without the owner. When it has stopped too, waiting for it comes to nothing.
  def other_goes_on? = waits_for_other? && !busy.deletion_stopped? && !busy.creation_stopped?

  # Why it can't be deleted now, or nil. Shown in place of the button. Looked up once: the bell asks on every page.
  def refusal
    return @refusal if defined?(@refusal)

    @refusal = find_refusal
  end

  # Under the request lock: a stuck change of this tenant is superseded, the tenant marked deleting, and the next step
  # taken. Returns the change or run it started, or :cleared when the row went at once.
  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      supersede!(actor)
      Audit.record(actor:, action: Audit::Actions::TENANT_DELETING, target: tenant, changes: { "state" => [ tenant.state, "deleting" ] })
      tenant.update!(state: "deleting", note: nil)
      tenant.advance_deletion!(actor:)
    end
  end

  def conflict_message = "Another tenant change was opened just now: open it from Activity, or try again."

  private

  def find_refusal
    return "A legacy tenant is deleted only once it's empty, by LEGACY-TENANT-DELETE, which removes its root." if tenant.legacy?
    if (vms = in_it).any?
      return "#{vms.to_sentence} #{vms.one? ? 'is' : 'are'} in tenant #{tenant.name}, or on the way there: retire #{vms.one? ? 'it' : 'them'} first."
    end
    if (files = naming).any?
      return "The access #{files.one? ? 'file' : 'files'} of #{files.to_sentence} #{files.one? ? 'names' : 'name'} tenant #{tenant.name}: revoke grants from it, " \
             "and retire its instances, first."
    end
    if (kept = keeping_its_key).any?
      return "#{kept.to_sentence} still #{kept.one? ? 'has' : 'have'} #{tenant.name}'s deploy key: remove it under Deploy key first."
    end
    return busy_refusal if busy
    if (open = ChangeRequest.where(state: ChangeRequest::OPEN).find_by(target_path: Generated::TenantsFile::PATH))
      return "Change ##{open.id} for the tenants file is still open: approve or reject it first."
    end
    if (stuck = stuck_change)
      return "Change ##{stuck.id} for tenant #{stuck.tenant_key} is merged but not applied: Plan again or finish it first." if stuck.tenant_key != tenant.key
      return "Change ##{stuck.id}, this deletion's #{stuck.tenant_step} step, is merged but not applied: Plan again it from its page to go on." if DELETION_STEPS.include?(stuck.tenant_step)
      return "Change ##{stuck.id} stopped around its merge, so GitHub may still merge it: Plan again it first, to learn whether it was merged." unless stuck.merged?
    end
    return "A run is #{tenant.unassigning? ? 'unassigning' : 'assigning'} #{tenant.interface_name} now: wait for it to end." if tenant.assigning? || tenant.unassigning?
    if (root = tenant.root_change_request)&.pending?
      return "Change ##{root.id} is writing tenant #{tenant.name}'s root: #{root.merged? ? 'Plan again it and apply it' : 'approve or reject it'} first."
    end

    nil
  end

  # Another tenant being made or deleted: one at a time.
  def busy = (@busy ||= Tenant.networked.where.not(id: tenant.id).where.not(state: "ready").order(:key).first)

  def busy_refusal = "Tenant #{busy.name} is being #{busy.state == 'deleting' ? 'deleted' : 'created'}: one tenant at a time."

  def reset_checks
    @stuck_change = @busy = nil
    remove_instance_variable(:@refusal) if defined?(@refusal)
    tenant.reload
  end

  # VMs in it as main has them, and requests and moves on their way there.
  def in_it
    placed = Tenant.placed_among(Instance.current.where(tenant: tenant.placement_keys).order(:name)).map(&:name)
    (placed | ChangeRequest.pending.where(root: tenant.placement_keys, kind: %w[request move]).map(&:instance_name)).sort
  end

  # Instances of other tenants that kept its deploy key when they moved (SSH-KEYS), unless its removal was asked for: without the
  # tenant nobody would know whose key that is.
  def keeping_its_key
    key = SshKey.deploy_of(tenant.key) or return []
    going = SshKeyRemoval.pending.where(fingerprint: key.fingerprint).pluck(:instance_id)
    key.elsewhere.reject { going.include?(_1.id) }.map(&:name)
  end

  # Access files that name it, on main or in an open change: a VM's in it, or one granting from it.
  def naming
    files = ChangeRequest.access_states.filter_map do |name, states|
      name if states.any? { |s| s["tenant"] == tenant.key || s["grants"].to_a.any? { _1["from"] == "tenant" && _1["source"] == tenant.key } }
    end
    # Tenants' files (ACCESS-PORTS): its own, with outbound rules left, and others' with rules from it.
    files.sort + ChangeRequest.tenant_access_states.filter_map do |key, states|
      "tenant #{key}" if states.any? { |s| key == tenant.key || s["rules"].any? { _1["from"] == "tenant" && _1["source"] == tenant.key } }
    end
  end

  # A tenant change stuck: failed after its merge, so it still holds the tenants file, or failed around its merge, so
  # GitHub may yet merge it (ChangeRequest#plan_again?, as failed! keeps it).
  def stuck_change
    @stuck_change ||= ChangeRequest.where(kind: "tenant", state: "failed", target_path: Generated::TenantsFile::PATH).order(:id).find(&:plan_again?)
  end

  # Only a creation's change (create or assign), merged and stuck, from before the deletion started; refusal turns away
  # every other stuck change.
  def supersede!(actor)
    stuck = stuck_change or return
    stuck.update!(state: "superseded", failure: "#{stuck.failure} Superseded by tenant #{tenant.name}'s deletion.".strip.first(1000))
    Audit.record(actor:, action: Audit::Actions::CHANGE_SUPERSEDED, target: stuck, changes: { "state" => %w[failed superseded] })
  end

  def deletable
    reason = refusal and errors.add(:base, reason)
  end
end

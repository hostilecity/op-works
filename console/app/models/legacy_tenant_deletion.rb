# Delete an emptied legacy tenant and its root (LEGACY-TENANT-DELETE, FR-6.7, FR-2.4, ADR 0023 points 2 and 3; mockup
# tenant-legacy.html, the Delete card). One change, kind tenant_root, deletes the whole folder tf-config/projects/<name>/,
# hand-written files included: the one change that removes files the console didn't write (the owner's exception to
# ADR 0004, 2026-12-13), only with the root's state empty, and only through a pull request the owner approves with a
# second factor. Confirmed by typing the tenant's name (ConfirmsName).
#
# Refused, with the first reason that applies, while:
#   - a VM is in it (an instance current there), or a request or a move is on its way in or out;
#   - any change on its root is pending, a move holds it, or a run other than a plan is using it;
#   - an access file on main or in an open change is one of its VMs' (by their instance rows);
#   - main still has services files for its VMs, a backup policy among them, as its last plan read them;
#   - it holds the console's own VM (config/console.yml console_vm: platform, until CONSOLE-MOVE-RUNBOOK's move);
#   - a worker plan hasn't read it since its last change, or its state held a managed resource then, or that plan
#     wasn't "No changes.";
#   - its folder held an instance_, import_ or removed_ file on main then, or its providers.tf still passes a tenant's
#     port group (TENANT-RENAME's mapping): that line goes in a reviewed hand edit first.
#
# The worker checks it all again on main, the state read under the root's lock, when it proposes the change, and in the
# apply before the merge; the web app checks it again at approval (ChangeRequest#approve!). The state object stays in
# the bucket, empty: the console never deletes bucket objects, and deleting state can't be undone. The owner may.
class LegacyTenantDeletion
  include ActiveModel::Model

  attr_reader :tenant, :change

  # The files whose presence means the root still declares, imports or forgets a VM (Generated::Writer's own).
  VM_FILES = /\A(?:instance|import|removed)_/

  validate :deletable

  # change: the deletion's own change, when it's checked again at approval, in the apply or by the writer: it and its
  # runs are left out of what's pending on the root.
  def initialize(tenant:, change: nil)
    @tenant = tenant
    @change = change
    super()
  end

  # Whether its page shows the card: a current legacy tenant's.
  def offered? = tenant.legacy? && !tenant.deleted?

  # The change deleting it now (open, or merged and not applied), or nil.
  def pending = tenant.delete_change_request&.then { _1.kind == "tenant_root" && _1.pending? ? _1 : nil }

  # Why it can't be deleted now, or nil. Shown in place of the button.
  def refusal
    return "#{label} is deleted already." if tenant.deleted?
    return "Only a legacy tenant's root is deleted this way: #{label} is a new tenant." unless tenant.legacy?

    vm_refusal || root_refusal || access_refusal || services_refusal || console_refusal || check_refusal || folder_refusal
  end

  # The recorded check, for the card's list when nothing refuses it: the plan that read the root, and when.
  def check_run = tenant.root_check_run

  # Under the request lock, checked again there. Returns the change.
  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      change = ChangeRequest.propose!(root: tenant.key, kind: "tenant_root", title: "Delete legacy tenant #{tenant.name} and its root", actor:,
                                      files: [ { "tenant_root" => { "tenant" => tenant.key, "step" => "delete" } } ],
                                      audit: { "tenant" => tenant.key, "root" => tenant.root, "root_files" => tenant.root_files.to_a })
      Audit.record(actor:, action: Audit::Actions::TENANT_DELETING, target: tenant, changes: { "change_request" => change.id })
      tenant.update!(delete_change_request: change)
      change
    end
  end

  # Check again: a plan of its root, which reads its state under the root's lock and records what the card needs.
  # Returns the run, or nil when a plan of it is queued or running already.
  def check!(actor:) = Runs.refresh_plans!(roots: [ tenant.key ], actor:).first

  def conflict_message = "Another change for #{label}'s root was opened just now: open it from its Activity tab."

  private

  def label = tenant.label

  def key = tenant.key

  def reset_checks = tenant.reload

  # Its VMs as the last plan read them, requests on their way in, and moves on their way out.
  def vm_refusal
    moves = ChangeRequest.pending.where(kind: "move", source_root: key).order(:id).to_a
    moving = moves.map(&:instance_name)
    requested = ChangeRequest.pending.where(root: key, kind: %w[request move]).map(&:instance_name)
    staying = (Instance.current.where(tenant: key).order(:name).pluck(:name) | requested) - moving
    return nil if staying.empty? && moves.empty?

    them = staying.size + moves.size == 1 ? "it" : "them"
    words = moves.map { "#{_1.instance_name}'s move (##{_1.id})" }.to_sentence
    done = moves.one? ? "isn't done" : "aren't done"
    return "#{label} still has #{staying.to_sentence}: move or retire #{them} first." if moves.empty?
    return "#{label} still has #{staying.to_sentence}, and #{words} #{done}: move or retire #{them} first." if staying.any?

    "#{words.upcase_first} out of #{label} #{done}: finish #{them} first."
  end

  # A change pending on its root (this one apart), a move holding it, or a run using it (a plan is only read-only).
  def root_refusal
    if (open = ChangeRequest.open_on([ key ], except: change&.id).first)
      return "Change ##{open.id} (#{open.title}) is deleting it already: approve or reject it from its page." if open.kind == "tenant_root"

      return "Change ##{open.id} (#{open.title}) is still pending on its root: approve, reject or finish it first."
    end
    if (reason = ChangeRequest.hold_refusal([ key ]))
      return reason
    end

    runs = Run.where(root: key, state: %w[queued running]).where.not(job_type: "plan")
    runs = runs.where("parameters->>'change_request' IS DISTINCT FROM ?", change.id.to_s) if change
    (run = runs.order(:id).first) ? "Run ##{run.id} (#{run.title}) is using its root: wait for it to end." : nil
  end

  # Access files, on main or in an open change, of VMs whose rows are its own (a VM retired from it whose access file's
  # removal isn't applied yet, say): their egress is its legacy network's. A grant's tenant source is always a new
  # tenant (TenantAccessRequest), so none names a legacy one.
  def access_refusal
    mine = Instance.where(tenant: key).pluck(:name)
    names = ChangeRequest.access_states.filter_map { |name, states| name if mine.include?(name) && states.any? }.sort
    return nil if names.empty?

    "The access #{names.one? ? 'file' : 'files'} of #{names.to_sentence} #{names.one? ? 'is' : 'are'} still on main or open: retire #{names.one? ? 'that instance' : 'those instances'} fully, or revoke the access, first."
  end

  # What main still says about its VMs' services and backups, as its last plan read them (Runs::ServicesSync).
  def services_refusal
    rows = InstanceService.where(tenant: key).order(:name).to_a
    return nil if rows.empty?

    backed = rows.select(&:backup_policy?).map(&:name)
    return "Main still has a backup policy for #{backed.to_sentence} in #{label}'s root: retire or move #{backed.one? ? 'it' : 'them'} first." if backed.any?

    "Main still has services files for #{rows.map(&:name).to_sentence} in #{label}'s root: retire or move #{rows.one? ? 'it' : 'them'} first."
  end

  def console_refusal
    console = Rails.configuration.x.console.fetch(:console_vm)
    return nil unless console[:tenant].to_s == key

    "#{label} holds the console's own instance, #{console[:name]}: it moves out by hand (CONSOLE-MOVE-RUNBOOK), and config/console.yml's console_vm then names its new tenant."
  end

  # The worker's last reading of its root (Runs::PlanJob): there, newer than any change merged on the root since, with
  # no managed resource in its state and a plan that showed no changes.
  def check_refusal
    run = check_run
    return "Its root hasn't been read for this card yet: Check again runs a plan that reads its state." unless tenant.root_checked_at && run

    merged = ChangeRequest.where(root: key).or(ChangeRequest.where(source_root: key)).where(merged_at: tenant.root_checked_at..).where.not(id: change&.id).order(:id).first
    return "Change ##{merged.id} was merged after plan ##{run.id} read its root: Check again." if merged
    return "Plan ##{run.id} couldn't read its state: its backend.tf isn't the state bucket's gcs backend at #{tenant.state_prefix}. Fix it by hand, then Check again." if tenant.root_resources.nil?
    if tenant.root_resources.positive?
      return "Its state held #{tenant.root_resources} managed #{tenant.root_resources == 1 ? 'resource' : 'resources'} when plan ##{run.id} read it: " \
             "retire or move them out, then Check again."
    end
    return "Its last plan (##{run.id}) showed \"#{run.summary}\", not \"No changes.\": apply main or fix its root by hand, then Check again." unless run.summary == "No changes."

    nil
  end

  def folder_refusal
    files = tenant.root_files.to_a.grep(VM_FILES)
    return "Its folder still held #{files.to_sentence} on main when plan ##{check_run.id} read it: Check again once #{files.one? ? 'it is' : 'they are'} gone." if files.any?

    groups = tenant.root_port_groups.to_a
    return nil if groups.empty?

    "Its providers.tf still passes tenant #{groups.to_sentence}'s port group (var.tenants[\"#{groups.first}\"]): remove that line in a reviewed hand edit first, then Check again."
  end

  def deletable
    reason = refusal and errors.add(:base, reason)
  end
end

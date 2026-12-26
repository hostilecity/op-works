# What a change request knows of a volume's Detach (VOLUME-DELETE-ATTACHED, ADR 0017): the worker takes the volume's disk off
# its running instance over the vSphere API and keeps its file (Runs::DetachWork). Its files, in one commit:
#
#   [ { "write" => values },                                        the instance's file without the volume
#     { "volumes" => { "name" => instance, "volumes" => [...] } } ]  its volumes file, which gains it
#
# detach_step: the act it is on, set before the act; nil while the volume is mounted as before. The page, Try again and
# Reject go by it and by what GitHub says, never by a guess.
# detach_facts: { "vm" => the instance's vSphere id and "unit" => the volume's SCSI unit, both as the plan that was approved
# had them, or as the owner approved since; "unmounted" => true from right before the first unmount until it is mounted again;
# "proven" => true once an unmount was proven, until then; "holder" => what still used it;
# "file_gone" => true; "rejecting" => { "run", "by" } }.
#
# Until its merge it can be rejected. From then on it holds its tenant's root (RootHold) and can only be finished.
module DetachChange
  extend ActiveSupport::Concern

  DETACH_STEPS = %w[unmounting unmounted merging detaching detached].freeze

  included do
    validates :detach_step, inclusion: { in: DETACH_STEPS }, allow_nil: true
  end

  class_methods do
    # The Detach that keeps runs that mount volumes or start containers off an instance, or nil: from its unmount until the
    # volume is mounted again or the change is over, and from its merge until it is done.
    def detaching_on(tenant, name)
      where(kind: "volume_detach", root: tenant).where.not(state: %w[applied rejected superseded]).where("detach_step IS NOT NULL OR merge_sha IS NOT NULL").order(:id).find { _1.instance_name == name }
    end
  end

  def detach? = kind == "volume_detach"

  def detach_fact(name) = detach_facts.to_h[name]

  def unmounted? = detach_fact("unmounted") == true

  def volume_name = File.basename(volume_path.to_s, ".vmdk")

  # Records the act about to be done, with what is known by then.
  def detach_step!(step, **facts)
    update_columns(detach_step: step, detach_facts: detach_facts.to_h.merge(facts.stringify_keys).compact, updated_at: Time.current)
  end

  # Mounted again: nothing is left of the unmount.
  def mounted_again! = detach_step!(nil, unmounted: nil, proven: nil, holder: nil)

  # "Finish detaching logs from db-1 first": how it keeps other changes and runs waiting.
  def detach_first = "Finish detaching #{volume_name} from #{instance_name} first (change ##{id})"

  # Whether Reject is offered: at every stop before the merge.
  def detach_rejectable? = detach? && !merged? && !rejecting? && pr_number.present? && (waiting_for_approval? || (failed? && plan_again?))

  # Reject asks GitHub first, which only the worker can (Runs::PullCloseJob): the pull request may be merged, and closed it
  # can't be. Meanwhile the change can't be approved or tried again.
  def ask_to_reject_detach!(actor)
    run = Runs.start!(job_type: "pull_close", parameters: { change_request: id }, actor:)
    update!(detach_facts: detach_facts.to_h.merge("rejecting" => { "run" => run.id, "by" => actor.email }))
  end

  # GitHub said its pull request is closed and not merged: it ends here. If this change unmounted the volume, the volumes run
  # mounts it again, a run of its own, so an instance that can't be reached never keeps the change open.
  def detach_rejected!(actor:)
    self.class.transaction do
      lock!
      asked = detach_fact("rejecting") or next false
      mount = unmounted?
      update!(state: "rejected", ended_by_label: asked["by"], failure: nil, replan_head_sha: nil, detach_facts: detach_facts.except("rejecting"))
      Audit.record(actor:, action: Audit::Actions::CHANGE_REJECTED, target: self, changes: { "pull_request" => pr_number })
      RootHold.release!(self) # kept when the merge's answer was lost
      mount_by_run!(actor:) if mount
      true
    end
  end

  # A volumes run of its own mounts the volume again, from main, which still attaches it: for a change that is over.
  def mount_by_run!(actor:)
    run = Runs.mount_volumes!(tenant: root, name: instance_name, actor:)
    detach_step!(nil, unmounted: nil, proven: nil, mount_run: run&.id)
  end

  # The volumes run that mounts the volume of a change that ended, or the latest after it (Retry).
  def mount_run
    first = detach_fact("mount_run") or return
    Run.where(job_type: "volumes", root:, id: first..).where("parameters->>'instance' = ?", instance_name).order(:id).last
  end

  # Reject couldn't close the pull request, or couldn't ask: nothing was done.
  def detach_not_rejected!(why) = with_lock { update!(failure: why.to_s.first(1000), detach_facts: detach_facts.to_h.except("rejecting")) }

  # Its pull request, merged on GitHub by someone, or by the console with the answer lost: main has it, so from here it can
  # only be finished. It takes the root's hold now if it is free, else when it is tried again (Runs::RenameWork#hold_merged!).
  # The approval stands only for the commit approved.
  def detach_merged!(sha, head:, failure: nil)
    self.class.transaction do
      lock!
      next false if merged?

      standing = approved_head_sha.present? && approved_head_sha == head
      update!(merge_sha: sha, merged_at: Time.current, replan_head_sha: nil, detach_facts: detach_facts.to_h.except("rejecting"), **(standing ? {} : ChangeRequest::APPROVAL_CLEARED),
              **(failure ? { state: "failed", failure: } : {}))
      self.class.transaction(requires_new: true) { RootHold.take!(self, held_roots) } unless RootHold.on(held_roots)
      true
    rescue ActiveRecord::RecordNotUnique
      true # the root's hold was taken just now: Try again waits for it
    end
  end

  # Merged, it waits for an approval of this disk on this VM, and nothing else: no plan is applied, so none has to be clean.
  # Its fingerprint tells one disk's place from another. On another VM, or at another place, nothing this change did to
  # the volume counts any more.
  def detach_asks!(vm:, unit:, why:, head: head_sha)
    moved = [ vm, unit ] != detach_facts.to_h.values_at("vm", "unit")
    fingerprint = Digest::SHA256.hexdigest([ "detach", volume_path, vm, unit, head ].join(" "))
    facts = detach_facts.to_h.merge("vm" => vm, "unit" => unit)
    facts = facts.except("unmounted", "proven", "holder", "mount_failed") if moved
    update!(state: "waiting_for_approval", plan_hash: fingerprint, plan_exact_hash: nil, plan_summary: plan_summary&.merge("plan_hash" => fingerprint), head_sha: head, base_sha: nil, needs_power_off: false, replan_head_sha: nil,
            failure: why, detach_step: (detach_step unless moved), detach_facts: facts, **ChangeRequest::APPROVAL_CLEARED)
  end

  # No VM on the host has the file: it is over, and lets its root go. gone: its file isn't on the datastore either.
  def detach_done!(gone:)
    self.class.transaction do
      update!(state: "applied", failure: nil, replan_head_sha: nil, detach_step: "detached", detach_facts: detach_facts.to_h.except("unmounted", "proven", "holder", "mount_failed").merge("file_gone" => (true if gone)).compact)
      RootHold.release!(self)
    end
  end

  private

  # The instance's file without the volume, and its own volumes file with it.
  def detach_files_match(shape)
    write, kept = files.first.to_h["write"], files.second.to_h["volumes"]
    fits = shape == [ [ "write" ], [ "volumes" ] ] && write.is_a?(Hash) && kept.is_a?(Hash) && kept["name"] == write["name"]
    return errors.add(:files, "must be the instance's file, then its volumes file, for a volume_detach") unless fits

    declares = ->(volumes) { Array(volumes).count { _1.is_a?(Hash) && _1["path"] == volume_path } }
    errors.add(:files, "must take the volume out of the instance's file and keep it in its volumes file") unless declares.(write["volumes"]).zero? && declares.(kept["volumes"]) == 1
  end
end

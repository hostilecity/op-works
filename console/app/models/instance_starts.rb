# The instances whose guest the console has started, or started again, since a time (LOCAL-TIME): by Start, a reboot, or a
# change's apply that made one or turned it off and on. A backup that was due while one was off starts only then, so its
# scheduled check waits (BackupChecksJob).
module InstanceStarts
  # The kinds whose apply always starts the instance they are about. Any other says which it powers off (needs_power_off).
  STARTS = %w[request rebuild].freeze

  module_function

  # Their names, which no two current instances share. One still under way counts.
  def names_since(time)
    ended = Run.where.not(started_at: nil).merge(Run.where(finished_at: nil).or(Run.where(finished_at: time..)))
    asked = ended.where(job_type: "reboot").where("reboot ->> 'asked_at' IS NOT NULL").or(ended.where(job_type: "power").where("power ->> 'asked_at' IS NOT NULL AND parameters ->> 'turn' = 'on'"))
    changes = ChangeRequest.where(id: ended.where(job_type: "apply").filter_map { _1.parameters["change_request"] })
    asked.filter_map { _1.parameters["instance"] unless _1.parameters["look_only"] }.to_set.merge(changes.flat_map { started_by(_1) })
  end

  def started_by(change)
    [ *change.plan_facts&.fetch("power_off", nil), (change.instance_name if change.kind.in?(STARTS) || change.needs_power_off) ].compact
  end
end

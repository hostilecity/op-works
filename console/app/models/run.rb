# One run of a job type (P1-RUNS, FR-S.1). Created only by Runs.start!, executed by its job on the worker.
class Run < ApplicationRecord
  STATES = %w[queued running waiting_for_approval succeeded failed cancelled].freeze
  FINISHED = %w[succeeded failed cancelled].freeze
  FAILURE_REASONS = {
    "interrupted" => "The worker stopped while it was running",
    "not_queued" => "The worker stopped before its job was queued",
    "exit_status" => "A command exited with an error",
    "locked" => "Another apply holds the Terraform root",
    "error" => "The worker hit an error",
    "check_failed" => "A connection test found a problem",
    "needs_approval" => "The plan changed: the new plan waits for approval",
    "refused" => "The change was refused before anything changed",
    "rejected" => "The change was rejected while it waited: nothing was merged",
    # How a reboot ended, when it isn't back (Reboot).
    "not_rebooted" => "The instance was not rebooted",
    "still_running" => "The instance was asked to reboot and is still running",
    "no_sign_in" => "The instance restarted, but the console can't sign in to it",
    "not_known" => "Whether the instance restarted isn't known",
    "not_back" => "The instance didn't come back in time",
    "lost" => "Whether the instance is back isn't known",
    # How a stop or start ended, when it isn't as asked (Power).
    "not_stopped" => "The instance was not stopped",
    "still_on" => "The instance was asked to stop and is still running",
    "not_started" => "The instance was not started",
    "not_up" => "The instance is on, but didn't answer in time",
    "power_not_known" => "Whether the instance is on isn't known",
    # How a switch of maintenance ended, when it didn't switch (MaintenanceSwitch).
    "not_switched" => "Maintenance wasn't switched",
    "switch_not_known" => "What visitors see now isn't known",
    "tunnel_down" => "The tunnel didn't connect again"
  }.freeze

  has_many :log_lines, -> { order(:position) }, class_name: "RunLogLine", dependent: :delete_all, inverse_of: :run

  validates :job_type, inclusion: { in: ->(_) { Runs.job_types + Runs::RETIRED_JOB_TYPES } }
  validates :state, inclusion: { in: STATES }
  validates :started_by_type, inclusion: { in: %w[operator system] }

  STATES.each { |state| define_method(:"#{state}?") { self.state == state } }

  # The reads the worker starts on a schedule for a VM's service tab: each runner and each tunnel every 5 minutes
  # (RunnerReadsJob, TunnelReadsJob), each PostgreSQL server and each Docker hourly (PostgresReadsJob, DockerReadsJob). Owner, 2026-12-17 (FR-1.4): the system's stay out of the run lists while
  # queued, running or once succeeded; a failed or cancelled one is listed, as is a read someone started (Refresh). Each
  # keeps its run page, which its VM's tab links.
  SCHEDULED_READS = %w[runner_read postgres_read tunnel_read docker_read ssh_keys_read].freeze
  QUIET_STATES = %w[queued running succeeded].freeze

  # The runs Activity, Overview and a tenant's page list.
  scope :listed, -> { where.not(job_type: SCHEDULED_READS, started_by_type: "system", state: QUIET_STATES) }

  # A tenant's interface runs belong to its change once that recorded the step (CHANGE-STEPS), one started again from the
  # tenant's page too.
  TENANT_STEPS = { "tenant_assign" => "assign_interface", "tenant_unassign" => "unassign_interface" }.freeze
  # Until the step has succeeded: an assignment after that is a run of its own.
  TENANT_STEP = <<~SQL.squish.freeze
    FROM change_steps JOIN change_requests ON change_requests.id = change_steps.change_request_id
    WHERE change_steps.name = CASE runs.job_type WHEN 'tenant_assign' THEN 'assign_interface' WHEN 'tenant_unassign' THEN 'unassign_interface' END
    AND change_requests.files -> 0 -> 'tenants' ->> 'tenant' = runs.root AND change_steps.created_at <= runs.created_at
    AND NOT EXISTS (SELECT 1 FROM runs done WHERE done.job_type = runs.job_type AND done.root = runs.root AND done.state = 'succeeded' AND done.id < runs.id
                    AND (done.id = change_steps.run_id OR done.created_at >= change_steps.created_at))
  SQL
  OF_TENANT = "EXISTS (SELECT 1 #{TENANT_STEP})".freeze
  OF_STEP = "EXISTS (SELECT 1 FROM change_steps WHERE change_steps.run_id = runs.id)".freeze

  # Runs that belong to no change (ACTIVITY-CHANGES): none names one, is a step of one, or is its tenant's.
  scope :apart, -> { where.not("runs.parameters ? 'change_request'").where.not(OF_STEP).where.not(OF_TENANT) }

  # The change each of these runs is part of, by run id; the same as apart's opposite, but for a change since deleted.
  def self.parts(runs)
    found = ChangeStep.where(run_id: runs.map(&:id)).order(:id).pluck(:run_id, :change_request_id).to_h
    runs.each { |run| run.parameters["change_request"]&.then { found[run.id] = _1.to_i } }
    tenants = runs.select { TENANT_STEPS.key?(_1.job_type) && !found.key?(_1.id) }
    found.merge!(of_tenants(tenants)) if tenants.any?
    changes = ChangeRequest.where(id: found.values.compact.uniq).index_by(&:id)
    found.filter_map { |id, change| [ id, changes[change] ] if changes[change] }.to_h
  end

  # The change this run is part of, or nil.
  def part_of = self.class.parts([ self ])[id]

  # The tenant's change each tenant's interface run is for (TENANT_STEP), the latest before it, by run id.
  def self.of_tenants(runs)
    latest = Arel.sql("(SELECT change_steps.change_request_id #{TENANT_STEP} ORDER BY change_steps.id DESC LIMIT 1)")
    where(id: runs.map(&:id)).where(OF_TENANT).pluck(:id, latest).to_h
  end

  # Activity and Overview refresh when a run appears or changes state (P1-OVERVIEW). Later, so a burst of changes
  # (the hourly plans: create, claim, finish) reaches open pages as one refresh (review R83-3).
  after_create_commit { refresh_lists }

  def finished? = FINISHED.include?(state)

  def job_class = Runs.job_classes.fetch(job_type)

  # root: the tenant (its key) or system root it ran in, shown with (Legacy) for a legacy tenant.
  def title = "#{job_type.humanize} ##{id}#{" · #{Tenants::Roots.label(root)}" if root}"

  # What the audit log calls this run.
  def audit_label = title

  def self.starter_columns(actor)
    return { started_by_type: "system", started_by_id: nil, started_by_label: "system" } if actor == Audit::SYSTEM
    raise ArgumentError, "a run is started by an operator or Audit::SYSTEM" unless actor.is_a?(Operator) && actor.id

    { started_by_type: "operator", started_by_id: actor.id, started_by_label: actor.email }
  end

  # queued -> running, by exactly one worker. Returns false if the run was not queued (cancelled, or claimed already).
  # Raises Runs::Paused while a deploy has paused runs (DeployPause); the run stays queued.
  def claim!(worker:, now: Time.current)
    claimed = Run.transaction do
      DeployPause.take_lock(shared: true)
      raise Runs::Paused if DeployPause.paused?(now:)

      updated = Run.where(id:, state: "queued").update_all(state: "running", started_at: now, heartbeat_at: now, worker:, updated_at: now)
      next false if updated.zero?

      reload
      Audit.record(actor: starter, action: Audit::Actions::RUN_STARTED, target: self, changes: { "job_type" => job_type, "worker" => worker })
      true
    end
    broadcast_state if claimed
    claimed
  end

  # Parked (Runs::Parked): running, its job enqueued again for parked_until and on no worker thread meanwhile.
  def parked? = running? && parked_until.present?

  # Parks the run until wait from now. Its heartbeat is set to then, so Runs.recover_interrupted! ends it only if its job
  # doesn't come back. Returns false when the run was ended meanwhile.
  def park!(wait, now: Time.current)
    parked = Run.where(id:, state: "running").update_all(parked_until: now + wait, heartbeat_at: now + wait, updated_at: now).positive?
    reload
    parked
  end

  # The parked run's job is back: running on worker again, as a claim would. Raises Runs::Paused while a deploy has paused
  # runs (the run stays parked). Returns false when it was ended meanwhile (its change rejected while it waited), which
  # the update's condition decides against ChangeRequest#reject!'s, so only one of the two goes ahead.
  def unpark!(worker:, now: Time.current)
    Run.transaction do
      DeployPause.take_lock(shared: true)
      raise Runs::Paused if DeployPause.paused?(now:)

      unparked = Run.where(id:, state: "running").where.not(parked_until: nil).update_all(parked_until: nil, heartbeat_at: now, worker:, updated_at: now).positive?
      reload
      unparked
    end
  end

  # The heartbeat. Returns false once the run is no longer running (ended elsewhere), so its job can stop.
  def beat!(now: Time.current) = Run.where(id:, state: "running").update_all(heartbeat_at: now).positive?

  # Ends the run if it is still in the state from (running, or queued for a run that never started), records it in the
  # audit log and tells open pages. Returns false, changing nothing, when the run was already ended elsewhere: a run
  # recovered as interrupted is never turned back into a success by its late job (review R71-2). actor: who ended it.
  def finish!(state, reason: nil, exit_status: nil, actor: starter, now: Time.current, from: "running")
    raise ArgumentError, "#{state} is not a finished state" unless FINISHED.include?(state)

    finished = Run.transaction do
      updated = Run.where(id:, state: from).update_all(state:, failure_reason: reason, exit_status:, finished_at: now, parked_until: nil, updated_at: now)
      next false if updated.zero?

      reload
      Audit.record(actor:, action: Audit::Actions::RUN_FINISHED, target: self,
                   changes: { "state" => [ from, state ], "reason" => reason, "exit_status" => exit_status }.compact)
      MaintenanceSwitch.new(self).ended! if job_type == "maintenance"
      # A Reject that waited for it says why it came to nothing (RenameChange#ask_to_reject!), however the run ended.
      change_request&.rejected_by_run!(actor: Audit::SYSTEM, failure: "It wasn't rejected: #{failure_said || failure_text}".first(1000)) if job_type == "pull_close" && state != "succeeded"
      true
    end
    broadcast_state if finished
    finished
  end

  def starter = started_by_type == "system" ? Audit::SYSTEM : Operator.find(started_by_id)

  # The change this run was started for (a propose, plan, apply, abandon or Fleet Security step), or nil: its page links
  # back to it (runs/_header).
  def change_request = parameters["change_request"]&.then { ChangeRequest.find_by(id: _1) }

  def failure_text = FAILURE_REASONS.fetch(failure_reason, failure_reason.to_s.humanize)

  # What a failed run said about its failure (RunJob's "Failed: " line), or nil.
  def failure_said = RunLogLine.failures([ id ])[id]

  # Why it failed, in plain words, when all it said itself is how its tool ended (FAILURE-WHY), or nil.
  def why = Runs::Why.of(self)

  # The one sentence a list, a card or a mail has for a failed run: why, or what it said, or its reason.
  def failed_because = why&.sentence || failure_said || failure_text

  # The run's header and its change's card on open pages (runs/_header, runs/_change), and what a plan reads for a legacy
  # tenant's Delete (tenants/_legacy_delete) or a sync's aliases (shared/_reach) or a read's repositories (instances/_runner_repositories), which each page fetches again: only it knows whose time zone its times are in.
  PARTS = { "plan" => %w[legacy_delete_refused_frame legacy_delete_ready_frame], "alias_sync" => %w[reach_frame], "repository_read" => %w[repositories_frame] }.freeze

  def broadcast_state
    ActiveRecord.after_all_transactions_commit { LivePart.reload(self, :state, "run_#{id}_header_frame", "run_#{id}_change_frame", *PARTS[job_type]) }
    refresh_lists
  end

  private

  # Instances and an instance's page too, for a reboot, a stop or start and a switch of maintenance, which they show.
  def refresh_lists
    Turbo::StreamsChannel.broadcast_refresh_later_to(:runs)
    Turbo::StreamsChannel.broadcast_refresh_later_to(:instances) if %w[reboot power maintenance].include?(job_type)
  end
end

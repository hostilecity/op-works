# One run of a job type (P1-RUNS, FR-S.1). Created only by Runs.start!, executed by its job on the worker.
class Run < ApplicationRecord
  STATES = %w[queued running waiting_for_approval succeeded failed cancelled].freeze
  FINISHED = %w[succeeded failed cancelled].freeze
  FAILURE_REASONS = {
    "interrupted" => "The worker stopped while it was running",
    "exit_status" => "A command exited with an error",
    "locked" => "Another apply holds the Terraform root",
    "error" => "The worker hit an error"
  }.freeze

  has_many :log_lines, -> { order(:position) }, class_name: "RunLogLine", dependent: :delete_all, inverse_of: :run

  validates :job_type, inclusion: { in: ->(_) { Runs.job_types } }
  validates :state, inclusion: { in: STATES }
  validates :started_by_type, inclusion: { in: %w[operator system] }

  STATES.each { |state| define_method(:"#{state}?") { self.state == state } }

  def finished? = FINISHED.include?(state)

  def job_class = Runs.job_classes.fetch(job_type)

  def title = "#{job_type.humanize} ##{id}#{" · #{project}" if project}"

  # What the audit log calls this run.
  def audit_label = title

  def self.starter_columns(actor)
    return { started_by_type: "system", started_by_id: nil, started_by_label: "system" } if actor == Audit::SYSTEM
    raise ArgumentError, "a run is started by an operator or Audit::SYSTEM" unless actor.is_a?(Operator) && actor.id

    { started_by_type: "operator", started_by_id: actor.id, started_by_label: actor.email }
  end

  # queued -> running, by exactly one worker. Returns false if the run was not queued (cancelled, or claimed already).
  def claim!(worker:, now: Time.current)
    claimed = Run.transaction do
      updated = Run.where(id:, state: "queued").update_all(state: "running", started_at: now, heartbeat_at: now, worker:, updated_at: now)
      next false if updated.zero?

      reload
      Audit.record(actor: starter, action: Audit::Actions::RUN_STARTED, target: self, changes: { "job_type" => job_type, "worker" => worker })
      true
    end
    broadcast_state if claimed
    claimed
  end

  def beat!(now: Time.current) = Run.where(id:, state: "running").update_all(heartbeat_at: now)

  # Ends the run, records it in the audit log and tells open pages. actor: who ended it (the starter, or the system for
  # an interrupted run).
  def finish!(state, reason: nil, exit_status: nil, actor: starter, now: Time.current)
    raise ArgumentError, "#{state} is not a finished state" unless FINISHED.include?(state)

    Run.transaction do
      update!(state:, failure_reason: reason, exit_status:, finished_at: now)
      Audit.record(actor:, action: Audit::Actions::RUN_FINISHED, target: self,
                   changes: { "state" => [ "running", state ], "reason" => reason, "exit_status" => exit_status }.compact)
    end
    broadcast_state
  end

  def starter = started_by_type == "system" ? Audit::SYSTEM : Operator.find(started_by_id)

  def failure_text = FAILURE_REASONS.fetch(failure_reason, failure_reason.to_s.humanize)

  # The run's header on open pages (runs/_header), replaced live by the worker.
  def broadcast_state
    Turbo::StreamsChannel.broadcast_replace_to(self, :state, target: "run_#{id}_header", partial: "runs/header", locals: { run: self })
  end
end

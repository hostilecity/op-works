module Runs
  # Records the steps a change's run takes (CHANGE-STEPS), beside the work and never in its way: the jobs only tell it what
  # they are about to do. Every call returns nil and raises nothing. A failure to record is logged by its class and
  # dropped, in a savepoint of its own, so it can't spoil a transaction of the caller's; nothing else is ever inside it.
  #
  # Steps follow each other: starting one ends the one before, which got that far. A run that stops leaves its step
  # running, and ChangeSteps reads that as stopped, so nothing has to be written when a worker dies.
  class StepRecorder
    # run: the run taking the steps. apply_run_id: the apply they belong to, when that is another (a follow-up's).
    def initialize(run, apply_run_id: nil)
      @run = run
      @apply_run_id = apply_run_id || run&.id
    end

    # The run goes on to this step. The same one again (a parked run, back) goes on with it.
    def start(name, subject: nil)
      record do
        step = current
        next if step && step.name == name.to_s && step.subject == subject

        ended(step, "done") if step
        ChangeStep.create!(change_request_id:, apply_run_id: @apply_run_id, run_id: @run.id, name: name.to_s, subject:, state: "running", started_at: Time.current, first_line: line + 1)
      end
    end

    # The step it is on is finished. note: why it had nothing to do (ChangeStep::NOTES).
    def done(note: nil) = record { current&.then { |step| ended(step, "done", note:) } }

    # The step it is on failed, and the run does something more before it stops (an instance powered on again).
    def failed = record { current&.then { |step| ended(step, "failed") } }

    # A step that ended was found not to have worked after all. Its time and its lines stay its own.
    def undone(name) = record { ChangeStep.where(apply_run_id: @apply_run_id, run_id: @run.id, name: name.to_s).last&.update!(state: "failed") }

    # Something about the step it is on (ChangeStep::NOTES), which it keeps when it ends.
    def noted(note) = record { current&.update!(note: note.to_s) }

    # A run of its own is due next. Recorded before it is started, so one that can't be is still on the list.
    def follows(name) = record { ChangeStep.create!(change_request_id:, apply_run_id: @apply_run_id, name: name.to_s, state: "follows") }

    # ... and this is it: the run started, or when none was because one was on its way already, that one, if it does this
    # change's work (counts?); else none, with a note that another was going. instance: whose it is, for a job type with
    # one run at a time per instance; else the tenant's. own: only a run that names this change does its work.
    def following(name, run, root:, instance: nil, own: false)
      record do
        step = ChangeStep.where(apply_run_id: @apply_run_id, name: name.to_s, state: "follows", run_id: nil).last or next
        next step.update!(run_id: run.id) if run.is_a?(Run)

        other = on_its_way(name, root, instance) or next
        if counts?(other, own)
          step.update!(run_id: other.id)
        elsif other.finished_at.nil? || (applied_at && other.finished_at >= applied_at)
          step.update!(note: "another_going")
        end
      end
    end

    private

    # The step this run is on.
    def current = ChangeStep.where(apply_run_id: @apply_run_id, run_id: @run.id, state: "running").order(:id).last

    def ended(step, state, note: nil) = step.update!(state:, note: note || step.note, finished_at: Time.current, last_line: line)

    # The latest run of the job type for the same target. A services' install names its change, not its instance.
    def on_its_way(name, root, instance)
      type = ChangeStep::FOLLOWS.fetch(name.to_s)
      runs = Run.where(job_type: type, root:)
      runs = runs.where("parameters->>'instance' = ?", instance) if instance
      runs = runs.where("parameters->>'change_request' = ?", change_request_id.to_s) if type == "service_install"
      runs.order(:id).last
    end

    # Whether a run that was on its way does what this change needs: one still queued, or started since the apply finished,
    # reads main with the change in it. One that was running before may have read main without it.
    def counts?(run, own)
      return false if own && run.parameters["change_request"].to_s != change_request_id.to_s

      run.queued? || (run.started_at.present? && applied_at.present? && run.started_at > applied_at)
    end

    # When the apply's own steps were done, or nil when that wasn't recorded.
    def applied_at
      own = ChangeStep.where(apply_run_id: @apply_run_id, run_id: @apply_run_id)
      own.maximum(:finished_at) unless own.exists?(state: "running")
    end

    def change_request_id = @run.parameters.fetch("change_request")

    # The last line of the run's log so far.
    def line = RunLogLine.where(run_id: @run.id).maximum(:position) || 0

    # Open pages of the change refresh with it.
    def record
      ChangeStep.transaction(requires_new: true) { yield }
      Turbo::StreamsChannel.broadcast_refresh_later_to("change", change_request_id, :steps)
      Turbo::StreamsChannel.broadcast_refresh_later_to(:change_steps) # and the lists that say the step a change is on
      nil
    rescue StandardError => e
      Rails.logger.error("[runs] a step of run #{@run&.id} wasn't recorded: #{e.class}")
      nil
    end
  end
end

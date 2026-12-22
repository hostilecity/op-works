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

    # A run of its own is due next. Recorded before it is started, so one that can't be is still on the list.
    def follows(name) = record { ChangeStep.create!(change_request_id:, apply_run_id: @apply_run_id, name: name.to_s, state: "follows") }

    # ... and this is it: the run started, or when none was because one was on its way already, that one. instance: whose
    # it is, for a job type with one run at a time per instance; else the tenant's.
    def following(name, run, root:, instance: nil)
      record do
        step = ChangeStep.where(apply_run_id: @apply_run_id, name: name.to_s, state: "follows", run_id: nil).last or next
        step.update!(run_id: (run.is_a?(Run) ? run : on_its_way(name, root, instance))&.id)
      end
    end

    private

    # The step this run is on.
    def current = ChangeStep.where(apply_run_id: @apply_run_id, run_id: @run.id, state: "running").order(:id).last

    def ended(step, state, note: nil) = step.update!(state:, note:, finished_at: Time.current, last_line: line)

    def on_its_way(name, root, instance)
      runs = Run.where(job_type: ChangeStep::FOLLOWS.fetch(name.to_s), root:)
      runs = runs.where("parameters->>'instance' = ?", instance) if instance
      runs.order(:id).last
    end

    def change_request_id = @run.parameters.fetch("change_request")

    # The last line of the run's log so far.
    def line = RunLogLine.where(run_id: @run.id).maximum(:position) || 0

    # Open pages of the change refresh with it.
    def record
      ChangeStep.transaction(requires_new: true) { yield }
      Turbo::StreamsChannel.broadcast_refresh_later_to("change", change_request_id, :steps)
      nil
    rescue StandardError => e
      Rails.logger.error("[runs] a step of run #{@run&.id} wasn't recorded: #{e.class}")
      nil
    end
  end
end

# Base of every job type's Solid Queue job (P1-RUNS, FR-S.1, ADR 0003). A subclass names its job type, declares its typed
# parameters, and implements execute(run, log). This class claims the run, keeps its heartbeat, gives the job the
# secrets it injects (masked in the log), and ends the run: succeeded, or failed with a reason.
#
#   class Runs::PlanJob < RunJob
#     job_type "plan"
#     parameter :project, :project
#     def execute(run, log) = command(log).run(%w[terraform plan], chdir: workspace)
#   end
class RunJob < ApplicationJob
  queue_as :runs
  # A run is never retried by the queue: a failed run ends as failed, and a new run is a new decision.
  discard_on StandardError

  class << self
    # arrives_in: the issue that implements it; until then Runs.start! refuses the type before anything is queued.
    def job_type(name = nil, arrives_in: nil)
      return @job_type unless name

      @job_type = name
      @arrives_in = arrives_in
    end

    def arrives_in = @arrives_in

    def parameter(name, kind, **options) = parameter_schema.define(name, kind, **options)

    def parameter_schema = (@parameter_schema ||= Runs::Parameters.new)
  end

  def perform(run_id)
    run = Run.find(run_id)
    return unless run.claim!(worker: "#{Socket.gethostname}:#{Process.pid}")

    log = RunLog.new(run, secrets: secrets_for(run))
    heartbeat = start_heartbeat(run)
    begin
      execute(run, log)
      run.finish!("succeeded")
    rescue Runs::Failure => e
      log.console("Failed: #{e.message}")
      run.finish!("failed", reason: e.reason)
    rescue StandardError => e
      log.console("Failed: #{e.class}") # the class only: an exception message can carry a value
      run.finish!("failed", reason: "error")
      raise
    ensure
      heartbeat&.kill
    end
  end

  # What a job type does. The types whose work arrives in a later issue never get here: Runs.start! refuses them.
  def execute(_run, _log) = raise(NotImplementedError, "#{self.class.job_type} arrives in #{self.class.arrives_in}")

  # The secret values this run injects into its tools, by name. Provider credentials arrive with P1-INTEGRATIONS; every
  # value returned here is masked in the log.
  def secrets_for(_run) = {}

  private

  def command(log, **options) = Runs::Command.new(log, **options)

  # A sign of life every HEARTBEAT_EVERY while the run is running (Runs.recover_interrupted!).
  def start_heartbeat(run)
    Thread.new do
      loop do
        sleep Runs::HEARTBEAT_EVERY
        ActiveRecord::Base.connection_pool.with_connection { run.beat! }
      end
    end
  end
end

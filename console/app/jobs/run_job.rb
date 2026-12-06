# Base of every job type's Solid Queue job (P1-RUNS, FR-S.1, ADR 0003). A subclass names its job type, declares its typed
# parameters, and implements execute(run, log). This class claims the run, gives the job the secrets it injects (masked
# in the log) and a tool runner that keeps the run's heartbeat, and ends the run: succeeded, or failed with a reason.
#
#   class Runs::PlanJob < RunJob
#     job_type "plan"
#     parameter :project, :project
#     def execute(run, log) = command(log).run(%w[terraform plan], chdir: workspace)
#   end
class RunJob < ApplicationJob
  queue_as :runs

  PAUSED_RETRY = 30.seconds # while a deploy has paused runs (DeployPause)

  class << self
    # arrives_in: the issue that implements it; until then Runs.start! refuses the type before anything is queued.
    def job_type(name = nil, arrives_in: nil)
      return @job_type unless name

      @job_type = name
      @arrives_in = arrives_in
    end

    def arrives_in = @arrives_in

    def parameter(name, kind, **options) = parameter_schema.define(name, kind, **options)

    # A check across parameters, once each is valid: the block returns { "name" => "message" } or nothing.
    def validate_parameters(&block) = parameter_schema.cross_check = block

    def parameter_schema = (@parameter_schema ||= Runs::Parameters.new)
  end

  # Never raises: a run ends as succeeded or failed, and is never retried by the queue (a new run is a new decision). An
  # unexpected exception is logged by its class only, here and in the worker's own log, since a message can carry a
  # value (review R71-3).
  def perform(run_id)
    @run = Run.find(run_id)
    begin
      return unless @run.claim!(worker: "#{Socket.gethostname}:#{Process.pid}")
    rescue Runs::Paused
      return retry_job(wait: PAUSED_RETRY) # a deploy is running: the run stays queued and is tried again
    end

    log = nil
    begin
      log = RunLog.new(@run, secrets: secrets_for(@run))
      execute(@run, log)
      @run.finish!("succeeded")
    rescue Runs::Ended
      nil # ended elsewhere (recovered or cancelled); that is already recorded
    rescue Runs::Failure => e
      (log || RunLog.new(@run)).console("Failed: #{e.message}")
      @run.finish!("failed", reason: e.reason, exit_status: e.exit_status)
    rescue StandardError => e
      (log || RunLog.new(@run)).console("Failed: #{e.class}")
      Rails.logger.error("[runs] run #{@run.id} (#{@run.job_type}) failed: #{e.class}")
      Rails.error.report(e, handled: true, source: "runs", context: { job_type: @run.job_type }) # Sentry (ADR 0016)
      @run.finish!("failed", reason: "error")
    end
  end

  # What a job type does. The types whose work arrives in a later issue never get here: Runs.start! refuses them.
  def execute(_run, _log) = raise(NotImplementedError, "#{self.class.job_type} arrives in #{self.class.arrives_in}")

  # The secret values this run uses, by name (an integration's credential, P1-INTEGRATIONS): every value returned here is
  # masked in the log.
  def secrets_for(_run) = {}

  private

  # A tool runner for this run: it sends the run's heartbeat while the tool runs (Runs.recover_interrupted!) and stops the
  # tool if the run is ended elsewhere. Work that takes long outside a command must call @run.beat! itself.
  def command(log, **options) = Runs::Command.new(log, on_tick: -> { @run.beat! }, **options)
end

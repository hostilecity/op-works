# Runs (P1-RUNS, FR-S.1, ADR 0003): the one way a change happens. A run is one job type from a fixed list, with typed
# parameters, executed by the worker, which alone holds the provider credentials.
#
#   Runs.start!(job_type: "plan", parameters: { project: "fleet" }, actor: Current.operator)
module Runs
  class Error < StandardError; end
  # A job type, or its parameters, refused before anything is queued.
  class Refused < Error
    attr_reader :errors

    def initialize(errors)
      @errors = errors
      super(errors.map { |name, message| "#{name} #{message}" }.join("; "))
    end
  end

  # Ends a run as failed with a reason, from inside a job.
  class Failure < Error
    attr_reader :reason

    def initialize(reason, message = reason.to_s.humanize)
      @reason = reason
      super(message)
    end
  end

  HEARTBEAT_EVERY = 15.seconds
  # A running run with no heartbeat for this long has lost its worker (NFR-2).
  STALE_AFTER = 90.seconds

  module_function

  # The job class for every job type, and nothing else (FR-S.1). Adding a job type is a reviewed code change.
  def job_classes
    {
      "plan" => Runs::PlanJob, "apply" => Runs::ApplyJob, "image_build" => Runs::ImageBuildJob,
      "service_check" => Runs::ServiceCheckJob, "service_apply" => Runs::ServiceApplyJob,
      "backup_apply" => Runs::BackupApplyJob, "restore_test" => Runs::RestoreTestJob
    }
  end

  def job_types = job_classes.keys

  # Validates the job type and parameters, then creates the run and queues its job, or raises Refused with nothing
  # queued. secret_names: the secrets the run will be given (shown by name only). Returns the run.
  def start!(job_type:, parameters:, actor:, commit_sha: nil, secret_names: [])
    job = job_classes[job_type.to_s] or raise Refused.new("job_type" => "is not a job type")
    raise Refused.new("job_type" => "#{job_type} is not available until #{job.arrives_in}") if job.arrives_in

    values, errors = job.parameter_schema.validate(parameters)
    raise Refused, errors if errors.any?
    raise Refused.new("commit_sha" => "must be a full commit id") if commit_sha && !commit_sha.match?(/\A\h{40}\z/)

    run = Run.create!(job_type: job_type.to_s, parameters: values, project: values["project"], commit_sha:,
                      secret_names: Array(secret_names).map(&:to_s).uniq.sort, **Run.starter_columns(actor))
    # Queued once the run is committed, so the worker never looks for a run that does not exist yet.
    ActiveRecord.after_all_transactions_commit { job.perform_later(run.id) }
    run
  end

  # Ends every running run whose worker stopped sending heartbeats as failed, with the reason interrupted (NFR-2). Runs
  # at worker start and every minute (config/recurring.yml). Another worker's live run keeps its heartbeat and is left
  # alone, so a deploy that starts the new worker before the old one finishes does not end the old one's run.
  def recover_interrupted!(now: Time.current)
    stale = Run.where(state: "running").where("heartbeat_at IS NULL OR heartbeat_at < ?", now - STALE_AFTER)
    stale.pluck(:id).count do |id|
      Run.transaction do
        run = Run.lock.find(id)
        next false unless run.running? && (run.heartbeat_at.nil? || run.heartbeat_at < now - STALE_AFTER)

        RunLog.new(run).console("Interrupted: the worker stopped while this run was running (last heartbeat #{run.heartbeat_at&.utc&.iso8601 || 'never'}).")
        run.finish!("failed", reason: "interrupted", actor: Audit::SYSTEM, now:)
        true
      end
    end
  end
end

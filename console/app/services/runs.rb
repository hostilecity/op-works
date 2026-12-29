# Runs (P1-RUNS, FR-S.1, ADR 0003): the one way a change happens. A run is one job type from a fixed list, with typed
# parameters, executed by the worker, which alone holds the provider credentials.
#
#   Runs.start!(job_type: "plan", parameters: { root: "legacy/fleet" }, actor: Current.operator)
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

  # Ends a run as failed with a reason, from inside a job. plan_again: a propose run's refusal whose remedy is outside the
  # change (main's network project applied by hand), so Plan again may plan the same pull request's head once that's
  # done (CHANGE-PR-CLEANUP).
  class Failure < Error
    # put_back: the root whose plan does more than the change, which Put it back puts right first (APPLY-MAIN).
    attr_reader :reason, :exit_status, :put_back

    def initialize(reason, message = reason.to_s.humanize, exit_status: nil, plan_again: false, put_back: nil)
      @put_back = put_back
      @reason = reason
      @exit_status = exit_status
      @plan_again = plan_again
      super(message)
    end

    def plan_again? = @plan_again
  end

  # A change's run found the change can never go on (CHANGE-PR-CLEANUP): its pull request conflicts with main, or was
  # never merged, so Plan again is no way on. The change fails for good, with its approval cleared, and a worker run
  # closes its pull request.
  class Final < Failure; end

  # The run was ended while its job was still working (recovered as interrupted, or cancelled): the job stops quietly.
  # A deploy has paused runs (DeployPause): the job waits and tries again.
  class Paused < Error; end

  class Ended < Error; end

  # A backup asked for while its instance reboots (INSTANCE-REBOOT): nothing was started.
  class Rebooting < Error; end

  # The job waits for something outside the console (CI, before an apply's merge) without holding a worker thread:
  # RunJob parks the run, still running, and enqueues its job again after wait (review of #253).
  class Parked < Error
    attr_reader :wait

    def initialize(wait)
      @wait = wait
      super("parked for #{wait.inspect}")
    end
  end

  HEARTBEAT_EVERY = 15.seconds
  # A running run with no heartbeat for this long has lost its worker (NFR-2).
  STALE_AFTER = 90.seconds
  # A queued run that never got its job (the worker crashed between saving it and queueing it) is ended after this.
  UNQUEUED_AFTER = 15.minutes

  module_function

  # The job class for every job type, and nothing else (FR-S.1). Adding a job type is a reviewed code change.
  def job_classes
    {
      "plan" => Runs::PlanJob, "propose" => Runs::ProposeJob, "apply" => Runs::ApplyJob, "image_build" => Runs::ImageBuildJob,
      "service_check" => Runs::ServiceCheckJob, "service_propose" => Runs::ServiceProposeJob, "service_apply" => Runs::ServiceApplyJob,
      "service_install" => Runs::ServiceInstallJob,
      "restore_test" => Runs::RestoreTestJob, "size_check" => Runs::SizeCheckJob, "backup_check" => Runs::BackupCheckJob, "restore" => Runs::RestoreJob,
      "integration_check" => Runs::IntegrationCheckJob,
      "fleet_retire" => Runs::FleetRetireJob, "alias_sync" => Runs::AliasSyncJob, "repository_read" => Runs::RepositoryReadJob,
      "tenant_assign" => Runs::TenantAssignJob, "tenant_unassign" => Runs::TenantUnassignJob, "pull_close" => Runs::PullCloseJob,
      "abandon" => Runs::AbandonJob, "pull_reconcile" => Runs::PullReconcileJob,
      "postgres_read" => Runs::PostgresReadJob, "postgres_maintenance" => Runs::PostgresMaintenanceJob, "postgres_upgrade" => Runs::PostgresUpgradeJob,
      "backup_now" => Runs::BackupNowJob,
      "runner_read" => Runs::RunnerReadJob, "runner_restart" => Runs::RunnerRestartJob,
      "services_restart" => Runs::ServicesRestartJob,
      "tunnel_read" => Runs::TunnelReadJob, "volumes" => Runs::VolumesJob,
      "reboot" => Runs::RebootJob, "maintenance" => Runs::MaintenanceJob,
      "docker_read" => Runs::DockerReadJob, "docker_prune" => Runs::DockerPruneJob, "container_logs" => Runs::ContainerLogsJob,
      "system_disk" => Runs::SystemDiskJob, "old_copy" => Runs::OldCopyJob, "power" => Runs::PowerJob, "ssh_keys" => Runs::SshKeysJob,
      "ssh_keys_read" => Runs::SshKeysReadJob, "ssh_keys_remove" => Runs::SshKeysRemoveJob
    }
  end

  def job_types = job_classes.keys

  # Job types no longer started, whose runs stay in history: fleet_preregister, a request's pre-registration before
  # FLEET-AGENT-SERVICE moved it into the services apply.
  RETIRED_JOB_TYPES = %w[fleet_preregister].freeze

  # Validates the job type and parameters, then creates the run and queues its job, or raises Refused with nothing
  # queued. secret_names: the secrets the run will be given (shown by name only). Returns the run.
  def start!(job_type:, parameters:, actor:, commit_sha: nil, secret_names: [])
    job = job_classes[job_type.to_s] or raise Refused.new("job_type" => "is not a job type")
    raise Refused.new("job_type" => "#{job_type} is not available until #{job.arrives_in}") if job.arrives_in

    values, errors = job.parameter_schema.validate(parameters)
    raise Refused, errors if errors.any?
    raise Refused.new("commit_sha" => "must be a full commit id") if commit_sha && !commit_sha.match?(/\A\h{40}\z/)

    # root: the tenant (its key) or system root the run is about, from its tenant or root parameter.
    run = Run.create!(job_type: job_type.to_s, parameters: values, root: values["tenant"] || values["root"], commit_sha:,
                      secret_names: Array(secret_names).map(&:to_s).uniq.sort, **Run.starter_columns(actor))
    # Queued once the run is committed, so the worker never looks for a run that does not exist yet. The queue is another
    # database, so the two can't commit together: the job's id is kept, and a run that never got one is ended
    # (recover_interrupted!).
    ActiveRecord.after_all_transactions_commit { run.update_columns(queued_job_id: job.perform_later(run.id).job_id) }
    run
  end

  # Starts a read-only plan of each of these roots (keys) that isn't already planning (P1-IMPORT, P1-DRIFT): from the
  # Instances page's Refresh, and every hour (RefreshPlansJob). Returns the runs started. One caller at a time, so the
  # hourly job and a Refresh never both start a plan of one root (review R79-8); each job is queued on commit.
  def refresh_plans!(roots:, actor:)
    Run.transaction do
      Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "runs.refresh_plans" ]))
      busy = Run.where(job_type: "plan", state: %w[queued running], root: roots).distinct.pluck(:root)
      (roots - busy).map { start!(job_type: "plan", parameters: { root: _1 }, actor:) }
    end
  end

  # Starts a sweep of the console's open pull requests (CHANGE-PR-CLEANUP), unless one is queued or running. Returns the
  # run, or nil.
  def reconcile_pulls!(actor:)
    Run.transaction do
      Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "runs.reconcile_pulls" ]))
      Run.where(job_type: "pull_reconcile", state: %w[queued running]).exists? ? nil : start!(job_type: "pull_reconcile", parameters: {}, actor:)
    end
  end

  # Starts a read of OPNsense's aliases (ACCESS-EGRESS), unless one is queued or running. Returns the run, or nil.
  def sync_aliases!(actor:)
    Run.transaction do
      Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "runs.sync_aliases" ]))
      Run.where(job_type: "alias_sync", state: %w[queued running]).exists? ? nil : start!(job_type: "alias_sync", parameters: {}, actor:)
    end
  end

  # Starts a read of the GitHub App's repositories (RUNNER-REGISTRATION-SCOPE), unless one is queued or running. Returns the run, or nil.
  def read_repositories!(actor:)
    Run.transaction do
      Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "runs.read_repositories" ]))
      Run.where(job_type: "repository_read", state: %w[queued running]).exists? ? nil : start!(job_type: "repository_read", parameters: {}, actor:)
    end
  end

  # Starts an Ansible check of an instance's services (P4-INSTALL), unless one is queued or running for it. Returns the
  # run, or nil when one was already on its way.
  def check_services!(tenant:, name:, actor:)
    Run.transaction do
      Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "runs.check_services:#{tenant}:#{name}" ]))
      busy = Run.where(job_type: "service_check", state: %w[queued running], root: tenant).where("parameters->>'instance' = ?", name).exists?
      busy ? nil : start!(job_type: "service_check", parameters: { tenant:, instance: name }, actor:)
    end
  end

  # A requested VM's first install of its services (SERVICES-MARKETPLACE), for its request change, after the apply that
  # created it, or again from its Services tab, unless one for that change is already queued or running.
  def install_services!(change:, actor:)
    Run.transaction do
      Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "runs.service_install:#{change.id}" ]))
      busy = Run.where(job_type: "service_install", state: %w[queued running]).where("parameters->>'change_request' = ?", change.id.to_s).exists?
      busy ? nil : start!(job_type: "service_install", parameters: { tenant: change.root, change_request: change.id }, actor:)
    end
  end

  # A size check of one instance (P5-SIZES), unless one is already queued or running.
  def check_sizes!(tenant:, name:, actor:) = start_once!("size_check", tenant:, name:, actor:)

  # A backup check, or a restore test, of one instance (P5-RUNS), unless one is already queued or running.
  def check_backups!(tenant:, name:, actor:) = start_once!("backup_check", tenant:, name:, actor:)

  def test_restore!(tenant:, name:, actor:) = start_once!("restore_test", tenant:, name:, actor:)

  # A read of one VM's GitHub runner, or a restart of it (SERVICE-TABS-RUNNER), unless one is already queued or running.
  def read_runner!(tenant:, name:, actor:) = start_once!("runner_read", tenant:, name:, actor:)

  def restart_runner!(tenant:, name:, actor:) = start_once!("runner_restart", tenant:, name:, actor:)

  # A restart of one VM's Docker daemon and long-lived containers (MOVE-RESTARTS-SERVICES): after a move, and from its
  # Docker tab. Unless one is already queued or running.
  # container: that one alone (SERVICE-TABS-DOCKER).
  def restart_services!(tenant:, name:, actor:, container: nil) = start_once!("services_restart", tenant:, name:, actor:, **{ container: }.compact)

  # A read of one instance's Docker, and its unused images removed (SERVICE-TABS-DOCKER), unless one is already queued or running.
  def read_docker!(tenant:, name:, actor:) = start_once!("docker_read", tenant:, name:, actor:)

  def prune_docker!(tenant:, name:, actor:) = start_once!("docker_prune", tenant:, name:, actor:)

  # The volumes step (VOLUME-DISKS) on one instance: after an Add or an Attach, unless one is already queued or running.
  # After a rebuild (VOLUME-REBUILD), with its change, so the run installs its services again once they are mounted.
  def mount_volumes!(tenant:, name:, actor:, change: nil) = start_once!("volumes", tenant:, name:, actor:, **({ change_request: change.id } if change).to_h)

  # The system disk's step (SYSTEM-DISK-GROW) on one instance, unless one is already queued or running.
  # keep_swap: it stops before it moves a swap partition, as nobody was told that it would.
  # Deletes the old copy a move of a service's data kept (MOUNT-MOVE), only when it is asked for.
  # change: or a FoundCopy, which no change made.
  def remove_old_copy!(change:, actor:)
    return start_once!("old_copy", tenant: change.root, name: change.instance_name, actor:, found_copy: change.id) if change.is_a?(FoundCopy)

    start_once!("old_copy", tenant: change.root, name: InstanceNames.new.now(change.root, change.instance_name, since: change.created_at), actor:, change_request: change.id)
  end

  def grow_system_disk!(tenant:, name:, actor:, keep_swap: false) = start_once!("system_disk", tenant:, name:, actor:, **(keep_swap ? { keep_swap: true } : {}))

  # The Tunnel tab's read (CLOUDFLARE-TUNNEL-SERVICE) of one instance, unless one is already queued or running.
  def read_tunnel!(tenant:, name:, actor:) = start_once!("tunnel_read", tenant:, name:, actor:)

  # The PostgreSQL tab's read, and Back up now (SERVICE-TABS-POSTGRES), of one instance, unless one is queued or running.
  def read_postgres!(tenant:, name:, actor:) = start_once!("postgres_read", tenant:, name:, actor:)

  # Its key isn't the Ansible one a reboot shares, so it is refused (Rebooting) while the instance reboots, decided under
  # the root's lock (RootTurn, INSTANCE-REBOOT). extra: a rebuild's (RebuildRequest#back_up!).
  def back_up_now!(tenant:, name:, actor:, **extra)
    Run.transaction do
      RootTurn.take([ tenant ])
      if (run = Reboot.on([ tenant ]).find { _1.parameters["instance"] == name })
        raise Rebooting, "#{name} is #{{ 'reboot' => 'rebooting', 'stop' => 'stopping', 'start' => 'starting' }.fetch(Reboot.noun(run))}: back it up when that's done."
      end

      start_once!("backup_now", tenant:, name:, actor:, **extra)
    end
  end

  # What a second factor given once allows (CODE-DIALOG), so pressing it again starts nothing more: the minor upgrade, and a
  # database replaced with its backup, which waits for any restore on the instance too.
  def upgrade_postgres!(tenant:, name:, actor:) = start_once!("postgres_upgrade", tenant:, name:, actor:)

  def replace_database!(tenant:, name:, actor:, **parameters) = start_once!("restore", tenant:, name:, actor:, **parameters)

  # Puts a tenant's deploy key on its instances that aren't known to have it (SSH-KEYS), unless a run is at it. change: the one
  # that approved it, whose step it is. Returns the run, or nil.
  def put_keys!(tenant:, actor:, change: nil)
    Run.transaction do
      Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "runs.ssh_keys:#{tenant}" ]))
      busy = Run.where(job_type: "ssh_keys", state: %w[queued running], root: tenant).exists?
      busy ? nil : start!(job_type: "ssh_keys", parameters: { tenant:, change_request: change&.id }.compact, actor:)
    end
  end

  # Takes the keys that were asked to go (SshKeyRemoval) off a tenant's instances, unless a run that will is waiting. Returns it, or nil.
  def take_keys_off!(tenant:, actor:)
    Run.transaction do
      Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "runs.ssh_keys_remove:#{tenant}" ]))
      waits = Run.where(job_type: "ssh_keys_remove", state: "queued", root: tenant).exists? # one that runs has read its list
      waits ? nil : start!(job_type: "ssh_keys_remove", parameters: { tenant: }, actor:)
    end
  end

  # Reads which keys open a tenant's instances (SSH-KEYS), unless a run is at it. Returns the run, or nil.
  def read_ssh_keys!(tenant:, actor:)
    Run.transaction do
      Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "runs.ssh_keys_read:#{tenant}" ]))
      busy = Run.where(job_type: "ssh_keys_read", state: %w[queued running], root: tenant).exists?
      busy ? nil : start!(job_type: "ssh_keys_read", parameters: { tenant: }, actor:)
    end
  end

  # The same as put_keys! for what approved instances still wait for: only where one of them is on.
  def put_owed_keys!(key)
    return unless key.everywhere_at

    started = key.missing.reject { _1.power_state == "off" }.map(&:tenant).uniq.map { |tenant| put_keys!(tenant:, actor: Audit::SYSTEM, change: (key.put_by if key.tenant)) }
    started.compact.first
  end

  # Starts job_type for one instance unless one is queued or running for it. Returns the run, or nil.
  def start_once!(job_type, tenant:, name:, actor:, **extra)
    Run.transaction do
      Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "runs.#{job_type}:#{tenant}:#{name}" ]))
      busy = Run.where(job_type:, state: %w[queued running], root: tenant).where("parameters->>'instance' = ?", name).exists?
      busy ? nil : start!(job_type:, parameters: { tenant:, instance: name, **extra }, actor:)
    end
  end

  # The instances a change's apply finds off and turns on, by name: undoing a move leaves one in the other tenant. Each is
  # owed a stop (INSTANCE-POWER; owner, 2026-12-26) until its run has started or someone presses Stop or Start.
  def owe_stops!(change, names) = Instance.current.where(name: names).update_all(stop_owed_for: change.id)

  # Starts that stop, unless one or a look at its power is queued or running. Returns the run, or nil. What becomes of it is
  # the run's to say: one that fails is among what needs the owner.
  def stop_again!(instance)
    Run.transaction do
      run = start_once!("power", tenant: instance.tenant, name: instance.name, actor: Audit::SYSTEM, turn: "off", change_request: instance.stop_owed_for)
      instance.update_columns(stop_owed_for: nil) if run
      run
    end
  end

  # Every minute, after recover_interrupted!: the stops still owed whose change has no apply left, because its worker was killed or
  # the stop couldn't start then, and a rebuild's once its services are installed. Returns how many it started.
  def start_owed_stops!
    Instance.current.where.not(stop_owed_for: nil).order(:id).to_a.count do |instance|
      change = ChangeRequest.find(instance.stop_owed_for)
      next false if Run.where(job_type: "apply", state: %w[queued running]).where("parameters->>'change_request' = ?", change.id.to_s).exists?
      next false if change.kind == "rebuild" && !rebuild_finished?(change)

      stop_again!(instance)
    end
  end

  # Whether a rebuilt instance has its volumes and services again, so it can be stopped as it was (owner, 2026-12-26). Until
  # then it stays on, also after an install that failed: its Retry, or a services change applied since, puts them in.
  def rebuild_finished?(change)
    succeeded = Run.where(state: "succeeded").where("parameters->>'change_request' = ?", change.id.to_s)
    return false unless change.applied? && succeeded.exists?(job_type: "volumes")
    return true if change.services_plan_hash.nil? || succeeded.exists?(job_type: "service_install")

    ChangeRequest.where(kind: "services", state: "applied", root: change.root, id: (change.id + 1)..).any? { _1.instance_name == change.instance_name }
  end

  # Ends every running run whose worker stopped sending heartbeats as failed, with the reason interrupted (NFR-2). Runs
  # at worker start and every minute (config/recurring.yml). Another worker's live run keeps its heartbeat and is left
  # alone, so a deploy that starts the new worker before the old one finishes does not end the old one's run.
  #
  # Also ends a queued run that never got its job (review R71-13), one whose job the queue lost, and a reboot, a stop or start, or a switch
  # of maintenance that waited too long (Reboot.expire!, Power.expire!, MaintenanceSwitch.expire!), and a restart of containers (DockerRequest.expire!). Every apply
  # on a root would wait for its reboot (INSTANCE-REBOOT), and a rename for a switch. A database restored from a backup (OPS-CONSOLE-RECOVERY) has
  # the runs queued when it was taken, with a queue that has none of their jobs: left queued, each would refuse every
  # later run like it. They end, and never start by themselves: an apply approved then may be long out of date.
  # Returns how many runs it ended.
  def recover_interrupted!(now: Time.current)
    stale = Run.where(state: "running").where("heartbeat_at IS NULL OR heartbeat_at < ?", now - STALE_AFTER).pluck(:id)
    unqueued = Run.where(state: "queued", queued_job_id: nil).where(created_at: ...(now - UNQUEUED_AFTER)).pluck(:id)
    ended = stale.count do |id|
      end_run(id, now:, reason: "interrupted", note: ->(run) { interrupted_note(run) }) do |run|
        run.running? && (run.heartbeat_at.nil? || run.heartbeat_at < now - STALE_AFTER) && !(run.parked_until && job_pending?(run.queued_job_id))
      end
    end
    DeployPause.clear_stale!(now:)
    unqueued = unqueued.count do |id|
      end_run(id, now:, reason: "not_queued", note: ->(_) { "Not queued: the worker stopped before this run's job was queued." }) do |run|
        run.queued? && run.queued_job_id.nil?
      end
    end
    lost = Run.where(state: "queued").where.not(queued_job_id: nil).to_a.count do |waiting|
      job_lost?(waiting.queued_job_id) && end_run(waiting.id, now:, reason: "not_queued", note: ->(_) { "Not started: its job was lost while it waited." }, &:queued?)
    end
    ended + unqueued + lost + Reboot.expire!(now:) + Power.expire!(now:) + MaintenanceSwitch.expire!(now:) + DockerRequest.expire!(now:)
  end

  def interrupted_note(run)
    return "Interrupted: its job was lost while it waited, parked until #{run.parked_until.utc.iso8601}." if run.parked_until

    "Interrupted: the worker stopped while this run was running (last heartbeat #{run.heartbeat_at&.utc&.iso8601 || 'never'})."
  end

  # Whether the queue still holds the job, not finished: how a parked run's job is known to be alive (review of #253).
  # Solid Queue applies concurrency limits when a scheduled job turns ready, so a job due back can wait long after its
  # time, blocked behind an apply on its root or an Ansible run on its instance, for a busy or stopped worker, and its
  # run's heartbeat goes stale meanwhile. retry_job keeps the job's id, which is the run's queued_job_id. Solid Queue's
  # tables are in the queue database (config/environments/production.rb, SolidQueue::Record); where there are none (a
  # console not on Solid Queue), the heartbeat alone decides.
  def job_pending?(job_id)
    return false unless job_id && SolidQueue::Job.table_exists?

    SolidQueue::Job.where(active_job_id: job_id, finished_at: nil).exists?
  end

  # Whether the queue will never run the job: it has none unfinished, or its worker was killed as it took it, which leaves
  # it failed.
  def job_lost?(job_id)
    return false unless SolidQueue::Job.table_exists?

    SolidQueue::Job.where(active_job_id: job_id, finished_at: nil).where.missing(:failed_execution).none?
  end

  # Ends one run under its row lock if it is still in the state the block expects. finish! checks the state again.
  def end_run(id, now:, reason:, note:)
    Run.transaction do
      run = Run.lock.find(id)
      next false unless yield(run)

      RunLog.new(run).console(note.(run))
      run.finish!("failed", reason:, actor: Audit::SYSTEM, now:, from: run.state).tap do
        fail_change(run, note.(run))
        fail_image(run, note.(run))
      end
    end
  end

  # A change whose propose or apply run ended this way fails with it, so it never stays proposing or applying with no run
  # left to move it on (review R88-1). One merged before the stop offers Plan again. A fleet-cmdb run's change offers
  # to try that again (ADR 0015). Not one a later propose or apply run has taken on since: a worker that died after it put
  # a new plan up for approval ended this run's part, and the apply approved from it is that run's to end.
  def fail_change(run, message)
    from = { "propose" => "proposing", "apply" => "applying", "service_propose" => "proposing", "service_apply" => "applying", "fleet_retire" => :fleet }[run.job_type] or return
    change = ChangeRequest.find_by(id: run.parameters["change_request"]) or return
    return if from != :fleet && Run.where(job_type: %w[propose apply service_propose service_apply]).where("id > ? AND parameters->>'change_request' = ?", run.id, change.id.to_s).exists?

    message = change.with_power_note(message) # a Grow's sequence stopped with its instance off (Runs::VolumeSequence)
    from == :fleet ? change.fleet_failed!(message) : change.failed!(from:, message:)
  end

  # An image whose build run ended this way fails with it, so Images never shows it building forever (review R93-4).
  def fail_image(run, message)
    return unless run.job_type == "image_build"

    failed = Image.where(build_run_id: run.id, state: "building").update_all(state: "failed", failure: message, updated_at: Time.current)
    Turbo::StreamsChannel.broadcast_refresh_later_to(:images) if failed.positive?
  end
end

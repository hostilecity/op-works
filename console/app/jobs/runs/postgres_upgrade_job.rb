module Runs
  # A minor upgrade of PostgreSQL on one instance (SERVICE-TABS-POSTGRES, FR-4.2), from the Version tile, with a fresh
  # second factor: Ansible applies the postgres and backup_agent roles from main with postgres_pull and
  # backup_agent_rebuild (the roles' defaults/main.yml), which only this run sets. postgres:17 is pulled again and the
  # container recreated if the tag moved; with pgBackRest its image is rebuilt on it, without the cache, and postgres
  # redeployed. The data and settings stay; the app can't reach its database for about 30 seconds.
  #
  # An apply outside a change (ADR 0003's amendment): the services file doesn't change, only the image. So it runs only
  # while main's services are applied as they are: no services change open, and an Ansible check in step that is under a
  # day old and newer than the apply of the last services change to the VM's file, or the apply would carry more than the
  # image. Then it reads PostgreSQL again.
  class PostgresUpgradeJob < RunJob
    include AnsibleWork

    job_type "postgres_upgrade"
    NEEDED = %w[github_app vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour
    EXTRA_VARS = { "postgres_pull" => true, "backup_agent_rebuild" => true }.freeze
    CHECK_WITHIN = 1.day

    # Why the instance can't be upgraded now, or nil: what the tile offers and the job checks again.
    def self.refusal(instance)
      return "#{instance&.name || 'It'} isn't a current instance." unless instance
      # Recreating the container would take away the database the worker doing it uses.
      return "#{instance.name} runs this console: the upgrade would restart the database it uses." if MoveRequest.console_vm?(instance)

      read = PostgresRead.for(instance)
      return "PostgreSQL hasn't been read yet: press Refresh first." unless read
      return "The last read found no newer minor version of postgres:17." unless read.newer_version
      return RebuildRequest.busy_refusal(instance) if RebuildRequest.busy_refusal(instance) # VOLUME-REBUILD: a rebuild holds it
      held = DataMoveHold.refusal(instance.tenant, instance.name, stopped: true)
      return held if held

      request = ServicesRequest.new(instance:)
      return request.refusal if request.refusal

      check = ServiceCheck.latest_for(instance)
      unless check&.state == "in_sync"
        return "The last Ansible check of #{instance.name} is #{check ? check.state.humanize(capitalize: false) : 'missing'}: check its services first, so the upgrade applies only the image."
      end

      changed = last_services_change(instance)
      "The last Ansible check of #{instance.name} is from #{check.checked_at.utc.strftime('%-d %b %H:%M UTC')}: check its services again first, so the upgrade applies only the image." \
        if check.checked_at < CHECK_WITHIN.ago || (changed && check.checked_at < changed)
    end

    # When the VM's services file last changed on the VM: the latest applied services change's apply, or its merge.
    def self.last_services_change(instance)
      changes = ChangeRequest.through_renames(instance) { |name| Generated::ServicesFile.path_for(instance.tenant, name) }.where(state: "applied")
      [ changes.maximum(:merged_at), Run.where(id: changes.select(:apply_run_id)).maximum(:finished_at) ].compact.max
    end

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      instance = Instance.current.find_by(tenant:, name:)
      from = PostgresRead.for(instance)&.version if instance
      refusal = self.class.refusal(instance)
      raise Runs::Failure.new("refused", refusal) if refusal

      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        recap = playbook(log, workspace, host, secret_env(log), check: false, tags: %w[postgres backup_agent], extra_vars: EXTRA_VARS)
        raise Runs::Failure.new("check_failed", "The upgrade didn't finish#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}: the log says why.") unless recap&.finished?

        summary = "Pulled postgres:17 again and applied PostgreSQL#{' and its backups' if @hostvars['backup_agent_method']} (#{recap.changed} tasks changed), " \
                  "from #{from}. A read was started: the tab shows the version it finds."
        run.update_columns(summary:)
        log.console(summary)
        Runs.read_postgres!(tenant:, name:, actor: Audit::SYSTEM)
      end
    end
  end
end

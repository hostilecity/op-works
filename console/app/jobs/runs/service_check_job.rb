module Runs
  # Ansible in check mode on one instance (P4-INSTALL, FR-4.2, AC-4.2): ansible-playbook --check from main, limited
  # to its host, which changes nothing. Records what it found (ServiceCheck): in sync, drifted (tasks would change), or
  # failed (unreachable, a task failed, or the run stopped first). Daily for every instance with services
  # (ServiceChecksJob), and on demand from the instance's page. For a VM whose Fleet Security host the console stored, it
  # also reads whether Fleet Security has it online, for the fleet agent's card (FLEET-AGENT-SERVICE).
  class ServiceCheckJob < RunJob
    include AnsibleWork
    include FleetEnrollment

    job_type "service_check"
    NEEDED = %w[github_app vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    # One Ansible run per instance at a time: a check beside an apply would report the apply's half-done work.
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    SUMMARIES = { "in_sync" => "In sync: nothing would change.", "drifted" => "Drifted: %<changed>d tasks would change. Nothing was changed." }.freeze

    def secrets_for(run) = super.merge(fleet_secrets)

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        commit = clone(log, workspace)
        run.update_columns(commit_sha: commit)
        host = ansible_host(log, workspace, tenant, name)
        recap = playbook(log, workspace, host, secret_env(log), check: true)
        raise Runs::Failure.new("check_failed", unfinished(recap)) unless recap&.finished?

        state = recap.changed.zero? ? "in_sync" : "drifted"
        summary = "#{format(SUMMARIES.fetch(state), changed: recap.changed)}#{kept_note(log, workspace, host)}"
        record!(run, state, changed_tasks: recap.changed, commit_sha: commit)
        run.update_columns(summary:)
        log.console(summary)
      end
      read_liveness(log, tenant, name)
    rescue StandardError # a failure, or an error RunJob ends the run on: either way the latest check says failed
      record!(run, "failed", commit_sha: run.commit_sha)
      raise
    end

    private

    # On the console's own instance, what no apply of the console's changes (AnsibleWork#playbook): said, and not counted as
    # drift, which Check and approve would offer to put right.
    def kept_note(log, workspace, host)
      return unless console_host?

      recap = playbook(log, workspace, host, secret_env(log), check: true, kept: true)
      return " Its Docker and PostgreSQL couldn't be checked." unless recap&.finished?

      " Its Docker and PostgreSQL differ from main in #{recap.changed} #{'task'.pluralize(recap.changed)}: change them by hand." if recap.changed.positive?
    end

    def unfinished(recap)
      recap ? "The check didn't finish: #{recap.unreachable} unreachable, #{recap.failed} failed." : "The check didn't finish: Ansible left no recap in the log."
    end

    def record!(run, state, **values)
      Instance.record_check(ServiceCheck, tenant: run.root, name: run.parameters.fetch("instance"), run:, state:, checked_at: Time.current, **values)
    end
  end
end

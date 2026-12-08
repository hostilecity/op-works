module Runs
  # Ansible in check mode on one instance (P4-INSTALL, FR-4.2, AC-4.2): ansible-playbook --check --diff from main, limited
  # to its host, which changes nothing. Records what it found (ServiceCheck): in sync, drifted (tasks would change), or
  # failed (unreachable, a task failed, or the run stopped first). Daily for every instance with services
  # (ServiceChecksJob), and on demand from the instance's page.
  class ServiceCheckJob < RunJob
    include AnsibleWork

    job_type "service_check"
    NEEDED = %w[github vm_access].freeze
    parameter :project, :project
    parameter :instance, :name
    # One Ansible run per instance at a time: a check beside an apply would report the apply's half-done work.
    limits_concurrency to: 1, key: ->(run_id) { Run.find(run_id).then { "ansible:#{_1.project}:#{_1.parameters['instance']}" } }, duration: 1.hour

    SUMMARIES = { "in_sync" => "In sync: nothing would change.", "drifted" => "Drifted: %<changed>d tasks would change. Nothing was changed." }.freeze

    def execute(run, log)
      project, name = run.parameters.values_at("project", "instance")
      in_workspace(run) do |workspace|
        commit = clone(log, workspace)
        run.update_columns(commit_sha: commit)
        host = ansible_host(log, workspace, project, name)
        recap = playbook(log, workspace, host, secret_env(log), check: true)
        raise Runs::Failure.new("check_failed", unfinished(recap)) unless recap&.finished?

        state = recap.changed.zero? ? "in_sync" : "drifted"
        summary = format(SUMMARIES.fetch(state), changed: recap.changed)
        record!(run, state, changed_tasks: recap.changed, commit_sha: commit)
        run.update_columns(summary:)
        log.console(summary)
      end
    rescue StandardError # a failure, or an error RunJob ends the run on: either way the latest check says failed
      record!(run, "failed", commit_sha: run.commit_sha)
      raise
    end

    private

    def unfinished(recap)
      recap ? "The check didn't finish: #{recap.unreachable} unreachable, #{recap.failed} failed." : "The check didn't finish: Ansible left no recap in the log."
    end

    def record!(run, state, **values)
      ServiceCheck.create!(project: run.project, name: run.parameters.fetch("instance"), run:, state:, checked_at: Time.current, **values)
    end
  end
end

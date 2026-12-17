module Runs
  # Restart runner (SERVICE-TABS-RUNNER, FR-4.2), confirmed on the runner's tab: ansible/runner_restart.yml waits for the
  # current job to end (up to 30 minutes) and restarts the runner's service, checking again for a job in the same
  # command, so it doesn't cut a job it can see (one the runner accepts in that instant could still be: the window is
  # narrowed, not closed). A job still running fails the run with nothing restarted: Retry once it ends. A
  # restart is followed by a read, so the tab shows the runner again.
  class RunnerRestartJob < RunJob
    include AnsibleWork

    job_type "runner_restart"
    NEEDED = %w[github vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    MARKER = "OP_WORKS_RUNNER_RESTART ".freeze
    READS_REPORTS = true

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        recap = playbook(log, workspace, host, {}, check: false, file: "runner_restart.yml")
        fail!(run, "check_failed", "The restart didn't finish#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}: Retry.") unless recap&.finished?

        report = reported(run)
        fail!(run, "refused", report["error"].to_s.first(200)) if report["error"].present?
        fail!(run, "refused", "A job was still running after 30 minutes, so the runner wasn't restarted. Retry once it ends.") if report["busy"] || !report["restarted"]

        unless report["active"] == "active"
          fail!(run, "check_failed", "#{name}'s runner was restarted, but its service is #{report['active'].presence || 'in an unknown state'}, not active: read its journal on the instance.")
        end

        summary = "Restarted #{name}'s runner: its service is active."
        run.update_columns(summary:)
        log.console(summary)
      end
      Runs.read_runner!(tenant:, name:, actor: run.starter)
    end

    private

    # Ends the run as failed, its reason in words as its summary: the tab shows it beside Retry restart.
    def fail!(run, reason, message)
      run.update_columns(summary: message)
      raise Runs::Failure.new(reason, message)
    end

    def reported(run)
      message = play_messages(run, MARKER).last or raise Runs::Failure.new("error", "The play reported nothing.")
      report = JSON.parse(message.delete_prefix(MARKER))
      raise Runs::Failure.new("error", "The play's report isn't the shape runner_restart.yml prints.") unless report.is_a?(Hash) && report.key?("restarted")

      report
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "The play's report isn't the shape runner_restart.yml prints.")
    end
  end
end

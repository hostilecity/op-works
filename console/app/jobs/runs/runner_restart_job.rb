module Runs
  # Restart runners (SERVICE-TABS-RUNNER, RUNNER-REGISTRATION-SCOPE, FR-4.2), confirmed on the runner's tab:
  # ansible/runner_restart.yml restarts each of the install's runners once its own job has ended (up to 30 minutes),
  # checking again for a job in the same command, so it doesn't cut a job it can see (one a runner accepts in that
  # instant could still be: the window is narrowed, not closed). A runner still busy then is left running and fails the
  # run, the others restarted: Retry once its job ends. A restart is followed by a read, so the tab shows the runners again.
  class RunnerRestartJob < RunJob
    include AnsibleWork

    job_type "runner_restart"
    NEEDED = %w[github_app vm_access].freeze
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
        busy = Array(report["busy"]).map(&:to_s)
        restarted = Array(report["restarted"]).map(&:to_s)
        if busy.any?
          fail!(run, "refused", "#{busy.to_sentence} still ran a job after 30 minutes, so #{busy.one? ? "it wasn't" : "they weren't"} restarted" \
                                "#{"; #{restarted.to_sentence} #{restarted.one? ? 'was' : 'were'}" if restarted.any?}. Retry once #{busy.one? ? 'its job ends' : 'their jobs end'}.")
        end

        inactive = report["active"].to_h.reject { |_, state| state == "active" }
        if inactive.any?
          fail!(run, "check_failed", "Restarted, but #{inactive.map { |runner, state| "#{runner}'s service is #{state.presence || 'in an unknown state'}" }.to_sentence}, " \
                                     "not active: read its journal on the instance.")
        end

        summary = "Restarted #{restarted.to_sentence}: #{restarted.one? ? 'its service is' : 'their services are'} active."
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
      raise Runs::Failure.new("error", "The play's report isn't the shape runner_restart.yml prints.") unless report.is_a?(Hash) && report["restarted"].is_a?(Array)

      report
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "The play's report isn't the shape runner_restart.yml prints.")
    end
  end
end

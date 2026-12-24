module Runs
  # The one line a Docker playbook prints for the worker (SERVICE-TABS-DOCKER), and what it says when the play didn't get there.
  module DockerReport
    private

    # The report of ansible's file, or Runs::Failure. unreached: called first when the instance couldn't be reached.
    def docker_report(run, log, file, marker, unreached: nil, **options)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        recap = playbook(log, workspace, host, {}, check: false, file:, **options)
        if recap&.unreachable&.positive?
          unreached&.call
          stopped!(run, "check_failed", "#{name} can't be reached.")
        end
        stopped!(run, "check_failed", "It didn't finish on #{name}.") unless recap&.finished?

        reported(run, marker)
      end
    end

    def reported(run, marker)
      report = JSON.parse(play_messages(run, marker).last.to_s.delete_prefix(marker))
      report.is_a?(Hash) ? report : raise(JSON::ParserError)
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "The play reported nothing the console can read.")
    end

    # Ends the run as failed, its reason in words as its summary, which the tab shows.
    def stopped!(run, reason, words)
      run.update_columns(summary: words)
      raise Runs::Failure.new(reason, words)
    end
  end
end

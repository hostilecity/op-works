module Runs
  # Closes a change's pull request on GitHub once the change is closed unmerged: rejected, failed for good, or
  # superseded by a later change of its file (CHANGE-PR-CLEANUP; ACCESS-SEGMENTS part 5 for a tenant's), or its tenant is
  # cleared. Says why on the pull request first. Only the worker holds GitHub's token. Never closes a merged pull request,
  # nor one whose change can still go on (ChangeRequest#pull_live?); one closed already is left as it is, and its branch
  # always is. One GitHub says is merged while the change says otherwise fails the run, loudly (review of #273).
  class PullCloseJob < RunJob
    include GithubWork

    job_type "pull_close"
    parameter :change_request, :change_request, state: %w[rejected failed superseded]

    def execute(run, log)
      change = ChangeRequest.find(run.parameters.fetch("change_request"))
      raise Runs::Failure.new("refused", "change ##{change.id} has no pull request") unless change.pr_number
      raise Runs::Failure.new("refused", "change ##{change.id} is merged: its pull request stays as it is") if change.merged?
      raise Runs::Failure.new("refused", "change ##{change.id} can still go on: its pull request stays open") if change.pull_live?

      result = github_for(run).close_pull(change.pr_number, branch: change.branch, comment: change.pull_close_note)
      raise Runs::Failure.new("error", self.class.merged_unrecorded(change)) if result == :merged

      said = result == :closed ? "Closed pull request ##{change.pr_number}: change ##{change.id} was #{change.state}." : "Pull request ##{change.pr_number} was closed already."
      run.update_columns(summary: said)
      log.console(said)
    end

    # GitHub merged a pull request the console has as unmerged (review of #273): main holds its files, so nothing is
    # closed and the run fails, for the owner to settle by hand.
    def self.merged_unrecorded(change)
      "pull request ##{change.pr_number} is merged on GitHub, but change ##{change.id} is #{change.state} and unmerged in the console: " \
        "main holds its files. Check main and the instance, and settle it by hand"
    end
  end
end

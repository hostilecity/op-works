module Runs
  # Closes a change's pull request on GitHub once the change is closed unmerged: rejected, failed for good, or
  # superseded by a later change of its file (CHANGE-PR-CLEANUP; ACCESS-SEGMENTS part 5 for a tenant's), or its tenant is
  # cleared. Says why on the pull request first. Only the worker holds GitHub's token. Never closes a merged pull request,
  # whose change is on main, nor one whose change can still go on (ChangeRequest#pull_live?); one closed already is left
  # as it is, and its branch always is.
  class PullCloseJob < RunJob
    include GithubWork

    job_type "pull_close"
    parameter :change_request, :change_request, state: %w[rejected failed superseded]

    def execute(run, log)
      change = ChangeRequest.find(run.parameters.fetch("change_request"))
      raise Runs::Failure.new("refused", "change ##{change.id} has no pull request") unless change.pr_number
      raise Runs::Failure.new("refused", "change ##{change.id} is merged: its pull request stays as it is") if change.merged?
      raise Runs::Failure.new("refused", "change ##{change.id} can still go on: its pull request stays open") if change.pull_live?

      said = { closed: "Closed pull request ##{change.pr_number}: change ##{change.id} was #{change.state}.",
               already_closed: "Pull request ##{change.pr_number} was closed already.",
               merged: "Pull request ##{change.pr_number} is merged on GitHub: left as it is." }
             .fetch(github_for(run).close_pull(change.pr_number, branch: change.branch, comment: change.pull_close_note))
      run.update_columns(summary: said)
      log.console(said)
    end
  end
end

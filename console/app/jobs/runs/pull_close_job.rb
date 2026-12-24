module Runs
  # Closes a change's pull request on GitHub once the change is closed unmerged: rejected, failed for good, or
  # superseded by a later change of its file (CHANGE-PR-CLEANUP; ACCESS-SEGMENTS part 5 for a tenant's), or its tenant is
  # cleared. Says why on the pull request first. Only the worker holds GitHub's token. Never closes a merged pull request,
  # nor one whose change can still go on (ChangeRequest#pull_live?); one closed already is left as it is, and its branch
  # always is. One GitHub says is merged while the change says otherwise fails the run, loudly (review of #273).
  class PullCloseJob < RunJob
    include GithubWork

    job_type "pull_close"
    parameter :change_request, :change_request, state: %w[rejected failed superseded waiting_for_approval]

    def execute(run, log)
      change = ChangeRequest.find(run.parameters.fetch("change_request"))
      raise Runs::Failure.new("refused", "change ##{change.id} has no pull request") unless change.pr_number
      raise Runs::Failure.new("refused", "change ##{change.id} is merged: its pull request stays as it is") if change.merged?
      raise Runs::Failure.new("refused", "change ##{change.id} can still go on: its pull request stays open") if change.pull_live? && !change.rejecting?
      return close_rename(change, run, log) if change.kind == "rename"
      return reject_detach(change, run, log) if change.detach? && change.rejecting?

      result = github_for(run).close_pull(change.pr_number, branch: change.branch, comment: change.pull_close_note)
      raise Runs::Failure.new("error", self.class.merged_unrecorded(change)) if result == :merged

      say(run, log, result == :closed ? "Closed pull request ##{change.pr_number}: change ##{change.id} was #{change.state}." : "Pull request ##{change.pr_number} was closed already.")
    end

    # A rename's (INSTANCE-RENAME), which Reject waits for. One merged on GitHub goes on from there instead: main has the
    # rename, and an instance under a name the console doesn't know would be another one to it.
    def self.settle_rename(github, change)
      rejecting = change.rejecting?
      result = github.close_pull(change.pr_number, branch: change.branch, comment: change.pull_close_note)
      if result == :merged
        merge = github.merge_of(change.pr_number, branch: change.branch) or raise Runs::Failure.new("error", merged_unrecorded(change))
        change.merged_on_github!(merge, rejecting ? ", so it can't be rejected" : "")
      else
        rejecting ? change.rejected_by_run!(actor: Audit::SYSTEM) : change.pull_closed!
      end
      result
    rescue ActiveRecord::RecordNotUnique # a later change of its file is open
      raise Runs::Failure.new("error", merged_unrecorded(change))
    end

    # GitHub merged a pull request the console has as unmerged (review of #273): main holds its files, so nothing is
    # closed and the run fails, for the owner to settle by hand.
    def self.merged_unrecorded(change)
      "pull request ##{change.pr_number} is merged on GitHub, but change ##{change.id} is #{change.state} and unmerged in the console: " \
        "main holds its files. Check main and the instance, and settle it by hand"
    end

    private

    def close_rename(change, run, log)
      result = self.class.settle_rename(github_for(run), change)
      number = "Pull request ##{change.pr_number}"
      say(run, log, result == :merged ? "#{number} was merged on GitHub: change ##{change.id} goes on from there." : "#{number} is closed: change ##{change.id} was #{change.reload.state}.")
    end

    # A Detach's Reject (DetachChange): its pull request is closed first and GitHub asked again, as merged by hand meanwhile it
    # would leave main saying that a volume is unattached while it is being put back. Merged, it can only be finished.
    def reject_detach(change, run, log)
      github = github_for(run)
      number = "Pull request ##{change.pr_number}"
      closed = github.close_pull(change.pr_number, branch: change.branch, comment: change.pull_close_note)
      status = closed == :merged ? :merged : github.pull_status(change.pr_number, branch: change.branch)
      if status == :merged
        merge = github.merge_of(change.pr_number, branch: change.branch) or raise Runs::Failure.new("error", "#{number} was merged, but GitHub gave no merge commit")
        change.detach_merged!(merge, head: github.merged_head(change.pr_number), failure: "#{number} was merged on GitHub, so it can't be rejected. Try again to finish it")
        return say(run, log, "#{number} was merged on GitHub: change ##{change.id} can only be finished.")
      end
      raise Runs::Failure.new("error", "#{number} is still open") unless status == :closed

      change.detach_rejected!(actor: Audit::SYSTEM)
      say(run, log, "#{number} is closed: change ##{change.id} was rejected.")
    rescue Runs::Failure => e
      change.detach_not_rejected!("GitHub can't be reached, or didn't close the pull request. Nothing was done. Try again later")
      raise e
    end

    def say(run, log, said)
      run.update_columns(summary: said)
      log.console(said)
    end
  end
end

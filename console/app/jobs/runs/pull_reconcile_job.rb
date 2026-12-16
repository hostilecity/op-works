module Runs
  # The safety net under PullCloseJob (CHANGE-PR-CLEANUP): hourly (config/recurring.yml), lists the open pull requests
  # from console/change-<id> branches in the repository and closes each whose change can't go on, saying why on it:
  # rejected, failed for good, superseded by a later change of its file ("Superseded by #N"), merged through another
  # pull request, or not a change the console has. Before that, failed changes a later change of their file has passed
  # are marked superseded (ChangeRequest.supersede_passed!). A pull request whose change can still go on
  # (ChangeRequest#pull_live?) is never closed; no other pull request is ever touched, and no branch is deleted.
  class PullReconcileJob < RunJob
    include GithubWork

    job_type "pull_reconcile"
    limits_concurrency to: 1, key: ->(_run_id) { "pull_reconcile" }, duration: 30.minutes

    def execute(run, log)
      superseded = ChangeRequest.supersede_passed!(actor: Audit::SYSTEM)
      superseded.each { log.console("Change ##{_1.id} is superseded by change ##{_1.superseded_by_id}, a later change of #{_1.target_path}.") }
      github = github_for(run)
      pulls = github.open_change_pulls
      closed = pulls.filter_map do |pull|
        note = close_note(ChangeRequest.find_by(id: pull[:change_id]), pull)
        next log.console("Pull request ##{pull[:number]}: change ##{pull[:change_id]} can still go on, so it stays open.") unless note

        result = github.close_pull(pull[:number], branch: pull[:branch], comment: note)
        log.console("Pull request ##{pull[:number]} (change ##{pull[:change_id]}): #{result.to_s.humanize(capitalize: false)}.")
        pull[:number] if result == :closed
      end
      said = "#{pulls.size} open #{pulls.one? ? 'pull request' : 'pull requests'} of console changes; closed #{closed.any? ? closed.map { "##{_1}" }.to_sentence : 'none'}."
      run.update_columns(summary: said)
      log.console(said)
    end

    private

    # Why the pull request is closed, as said on it, or nil to leave it open: its change can still go on, or the change's
    # own merged pull request is somehow open still (GitHub is left to say).
    def close_note(change, pull)
      return "Closed by the Homelab Cloud console: it has no change ##{pull[:change_id]}. Its branch is left as it is." unless change
      return nil if change.pull_live?

      if change.merged?
        return nil if change.pr_number == pull[:number]

        "Closed by the Homelab Cloud console: change ##{change.id} was merged through ##{change.pr_number}. Its branch is left as it is."
      else
        change.pull_close_note
      end
    end
  end
end

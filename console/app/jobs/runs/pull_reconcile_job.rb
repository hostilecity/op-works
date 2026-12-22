module Runs
  # The safety net under PullCloseJob (CHANGE-PR-CLEANUP): hourly (config/recurring.yml), lists the open pull requests
  # from console/change-<id> branches in the repository and closes each whose change can't go on, saying why on it:
  # rejected, failed for good, superseded by a later change of its file ("Superseded by #N"), merged through another
  # pull request, or not a change the console has. Once they're listed, failed changes a later change of their file has
  # passed are marked superseded (ChangeRequest.supersede_passed!): an approved one, whose merge is otherwise unknown,
  # only when its pull request is listed open. A pull request whose change can still go on (ChangeRequest#pull_live?) is
  # never closed; no other pull request is ever touched, and no branch is deleted. One pull request GitHub fails on
  # doesn't stop the others; the run fails at the end, naming them.
  class PullReconcileJob < RunJob
    include GithubWork

    job_type "pull_reconcile"
    limits_concurrency to: 1, key: ->(_run_id) { "pull_reconcile" }, duration: 30.minutes

    def execute(run, log)
      github = github_for(run)
      pulls = github.open_change_pulls
      superseded = ChangeRequest.supersede_passed!(actor: Audit::SYSTEM, open: pulls.map { _1[:number] })
      superseded.each { log.console("Change ##{_1.id} is superseded by change ##{_1.superseded_by_id}, a later change of #{_1.target_path}.") }
      @newest = ChangeRequest.maximum(:id).to_i
      failed = []
      closed = pulls.filter_map do |pull|
        close(github, pull, log)
      rescue Runs::Failure => e
        failed << pull[:number]
        log.console("Pull request ##{pull[:number]} (change ##{pull[:change_id]}): #{e.message}")
        nil
      end
      ended_renames(pulls).each do |change|
        PullCloseJob.settle_rename(github, change)
        log.console("Change ##{change.id}: pull request ##{change.pr_number} was #{change.reload.merged? ? 'merged on GitHub, so the rename goes on' : 'closed already'}.")
      rescue Runs::Failure => e
        failed << change.pr_number
        log.console("Pull request ##{change.pr_number} (change ##{change.id}): #{e.message}")
      end
      said = "#{pulls.size} open #{pulls.one? ? 'pull request' : 'pull requests'} of console changes; closed #{closed.any? ? closed.map { "##{_1}" }.to_sentence : 'none'}."
      run.update_columns(summary: said)
      log.console(said)
      raise Runs::Failure.new("error", "couldn't settle #{failed.map { "##{_1}" }.to_sentence}: see above") if failed.any?
    end

    private

    # The renames that ended here with their pull request no longer open, while the console doesn't know whether it was
    # merged (INSTANCE-RENAME): until it does, no plan may take their new name for another instance.
    def ended_renames(pulls)
      open = pulls.map { _1[:number] }
      ChangeRequest.maybe_merged.where(state: %w[rejected failed superseded]).where.not(pr_number: open).order(:id).reject(&:pull_live?)
    end

    # Closes the pull request if its change can't go on. Returns its number when it closed it.
    def close(github, pull, log)
      change = ChangeRequest.find_by(id: pull[:change_id])
      note = close_note(change, pull)
      unless note
        log.console("Pull request ##{pull[:number]}: change ##{pull[:change_id]} #{change ? 'can still go on' : 'is newer than any this console has'}, so it stays open.")
        return nil
      end

      result = github.close_pull(pull[:number], branch: pull[:branch], comment: note)
      raise Runs::Failure.new("error", "it was merged on GitHub just now: settle it by hand") if result == :merged
      change.pull_closed! if change&.kind == "rename" && change.pr_number == pull[:number]

      log.console("Pull request ##{pull[:number]} (change ##{pull[:change_id]}): #{result.to_s.humanize(capitalize: false)}.")
      pull[:number] if result == :closed
    end

    # Why the pull request is closed, as said on it, or nil to leave it open: its change can still go on, or the change's
    # own merged pull request is somehow open still (GitHub is left to say). A change id above every change this console
    # has may be another console's, or one made after this database's backup was taken: never closed (review of #273).
    def close_note(change, pull)
      unless change
        return nil if pull[:change_id] > @newest

        return "#{Integrations::Github::CLOSE_MARK}: it has no change ##{pull[:change_id]}. Its branch is left as it is."
      end
      return nil if change.pull_live?

      if change.merged?
        return nil if change.pr_number == pull[:number]

        "#{Integrations::Github::CLOSE_MARK}: change ##{change.id} was merged through ##{change.pr_number}. Its branch is left as it is."
      else
        change.pull_close_note
      end
    end
  end
end

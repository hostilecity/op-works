module ChangeRequestsHelper
  STATES = { "waiting_for_approval" => [ :warn, "Waiting for your approval" ], "applying" => [ :warn, "Approved: merging and applying" ], "applied" => [ :ok, "Applied" ],
             "rejected" => [ :fail, "Rejected" ], "failed" => [ :fail, "Failed" ] }.freeze

  # A change's state, as its page and the page of a run started for it say it.
  def change_status(change)
    status(*change_state(change))
  end

  def change_state(change)
    return [ :fail, "Failed at step #{change.move_step_number}" ] if change.resume?
    return [ :warn, "Applying, step #{change.move_step_number} of 5" ] if change.kind == "move" && change.merged? && change.applying?
    if (wait = change.apply_wait)
      return [ :warn, wait == "behind" ? "Approved: waiting for an earlier apply to end" : "Approved: waiting for CI on pull request ##{change.pr_number}" ]
    end

    case change.state
    when "proposing" then [ :warn, change.fleet_state == "registering" ? "Pre-registering the host in fleet-cmdb" : "Opening the pull request and planning it" ]
    when "superseded" then [ :warn, superseded_words(change) ]
    else STATES.fetch(change.state)
    end
  end

  def superseded_words(change)
    return "Superseded by change ##{change.superseded_by_id}" if change.superseded_by_id # CHANGE-PR-CLEANUP

    change.kind == "move" ? "Reverted" : "Superseded by its tenant's deletion"
  end

  # The way back from a run to its change (runs/_header), named for what the owner does there next.
  def change_link_text(change)
    if change.waiting_for_approval? then "Review and approve change ##{change.id} →"
    elsif change.plan_again? then "Plan again on change ##{change.id} →"
    elsif change.resume? then "Resume, revert or abandon on change ##{change.id} →"
    else "Back to change ##{change.id} →"
    end
  end
  # A change's pull request on GitHub (P2-APPROVE-APPLY): built from the configured repository and the number, never from
  # a URL an API answered with. The repository is validated as owner/name when the integration is saved.
  def pull_request_url(change)
    repository = Integration.for("github").settings["repository"].to_s
    return nil unless change.pr_number && repository.match?(%r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z})

    "https://github.com/#{repository}/pull/#{change.pr_number.to_i}"
  end

  # A move's step on its page (TENANT-MOVE; mockup instance-move-run.html): done, failed, running or waiting. current:
  # the step it takes next (6 once it's done).
  def move_step_state(change, number, current)
    return :done if number < current
    return :waiting unless number == current

    { "failed" => :failed, "applying" => :running }.fetch(change.state, :waiting)
  end

  MOVE_SUBSTEPS = %w[restarted addressed dns].freeze

  # Step 4's three parts each show done once the step recorded reaches it; every line of a step done is done.
  def move_substep_done?(change, number, index, state)
    return true if state == :done
    return false unless number == 4

    reached = MOVE_SUBSTEPS.index(change.move_step.to_s)
    !reached.nil? && index <= reached
  end
end

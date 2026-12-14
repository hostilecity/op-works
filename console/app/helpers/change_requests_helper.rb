module ChangeRequestsHelper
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

module ChangeRequestsHelper
  # A change's pull request on GitHub (P2-APPROVE-APPLY): built from the configured repository and the number, never from
  # a URL an API answered with. The repository is validated as owner/name when the integration is saved.
  def pull_request_url(change)
    repository = Integration.for("github").settings["repository"].to_s
    return nil unless change.pr_number && repository.match?(%r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z})

    "https://github.com/#{repository}/pull/#{change.pr_number.to_i}"
  end
end

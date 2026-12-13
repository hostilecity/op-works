module Runs
  # Closes a tenant change's pull request on GitHub once the change is closed unmerged (rejected, or failed for good), or
  # its tenant is cleared (ACCESS-SEGMENTS part 5). Only the worker holds GitHub's token. Never closes a merged pull
  # request, whose change is on main; one closed already is left as it is.
  class PullCloseJob < RunJob
    job_type "pull_close"
    parameter :change_request, :change_request, state: %w[rejected failed]

    def secrets_for(_run)
      @integration = Integration.for("github")
      raise Runs::Failure.new("error", "GitHub isn't set up in Settings, Integrations") unless @integration.set_up?

      @token = begin
        @integration.credential
      rescue CredentialBox::Unreadable, CredentialBox::NoKey
        raise Runs::Failure.new("error", "GitHub's saved token can't be opened by this worker: save it again in Settings, Integrations")
      end
      { "github_token" => @token }
    end

    def execute(run, log)
      change = ChangeRequest.find(run.parameters.fetch("change_request"))
      raise Runs::Failure.new("refused", "change ##{change.id} isn't a tenant change: its pull request is closed by hand") unless change.kind == "tenant"
      raise Runs::Failure.new("refused", "change ##{change.id} has no pull request") unless change.pr_number
      raise Runs::Failure.new("refused", "change ##{change.id} is merged: its pull request stays as it is") if change.merged?

      github = Integrations::Github.new(repository: @integration.settings.fetch("repository"), token: @token, beat: -> { run.beat! })
      said = { closed: "Closed pull request ##{change.pr_number}: change ##{change.id} was #{change.state}.",
               already_closed: "Pull request ##{change.pr_number} was closed already.",
               merged: "Pull request ##{change.pr_number} is merged on GitHub: left as it is." }.fetch(github.close_pull(change.pr_number, branch: change.branch))
      run.update_columns(summary: said)
      log.console(said)
    end
  end
end

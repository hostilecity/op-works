module Runs
  # What the pull request jobs share (pull_close, pull_reconcile): GitHub's token, opened by the worker alone, and a
  # client for the integration's one repository.
  module GithubWork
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

    private

    def github_for(run) = Integrations::Github.new(repository: @integration.settings.fetch("repository"), token: @token, beat: -> { run.beat! })
  end
end

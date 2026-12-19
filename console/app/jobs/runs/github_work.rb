module Runs
  # What the pull request jobs share (pull_close, pull_reconcile): the GitHub App's private key, opened by the worker
  # alone, and a client for the integration's infrastructure repository, whose each use gets a token minted for it
  # (GITHUB-APP-REPLACES-TOKEN), masked in the run's log before it is used.
  module GithubWork
    def secrets_for(run)
      @integration = Integrations::GithubApp.integration
      raise Runs::Failure.new("error", "GitHub isn't set up in Settings, Integrations") unless @integration.set_up?

      key = begin
        @integration.credential
      rescue CredentialBox::Unreadable, CredentialBox::NoKey
        raise Runs::Failure.new("error", "GitHub's saved private key can't be opened by this worker: save it again in Settings, Integrations")
      end
      @app = Integrations::GithubApp.new(settings: @integration.settings, key:, beat: -> { run.beat! }, on_token: ->(token) { @run_log.add_secret("github_app_token", token) })
      Integrations::Checks::GithubApp.secrets(key, "github_app_key")
    end

    private

    def github_for(run) = Integrations::Github.new(repository: Integrations::GithubApp.repository(@integration), app: @app, beat: -> { run.beat! })
  end
end

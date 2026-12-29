module Runs
  # Reads the accounts the GitHub App is installed on and the repositories it sees there, read-only, for the runner's dialog
  # (RUNNER-REGISTRATION-SCOPE): Refresh there. The web app never calls GitHub, and a repository made, renamed or given to the app
  # since the integration's last test is in the list after this. It tests nothing: whether the app works is that test's to say.
  class RepositoryReadJob < RunJob
    include Runs::GithubWork

    job_type "repository_read"
    limits_concurrency to: 1, key: ->(_run_id) { "repository_read" }, duration: 15.minutes

    def execute(run, log)
      found = @app.installations
      left_out = found.transform_values { |values| Integrations::GithubApp.missing(values).keys.map { Integrations::GithubApp::PERMISSION_LABELS.fetch(_1) }.to_sentence }.compact_blank
      left_out.each { |login, lacks| log.console("Left out #{login}: the app has no #{lacks} there.") }
      found = found.except(*left_out.keys)
      raise Runs::Failure.new("refused", "The app isn't installed on any account that lets it register runners") if found.empty?
      raise Runs::Failure.new("refused", "GitHub has to be tested in Settings, Integrations first") unless Integrations::GithubApp.record_installations!(found, left_out:)

      count = found.sum { |_, values| values["repositories"].split(",").size }
      run.update_columns(summary: "Read #{ActionController::Base.helpers.pluralize(count, 'repository')} on #{found.keys.to_sentence.presence || 'no account'}.")
      log.console(run.summary)
    end
  end
end

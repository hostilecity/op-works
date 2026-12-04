module Runs
  # An integration's connection test (FR-S.5, ADR 0003 as amended): only the worker can decrypt a credential, so the
  # test runs here, as a catalog job with one closed parameter. It records the result on the integration and fails the
  # run (check_failed) when any check fails. The credential is masked in the log, and in the results Settings shows.
  class IntegrationCheckJob < RunJob
    job_type "integration_check"
    parameter :integration, :choice, in: Integrations::Catalog.keys

    limits_concurrency to: 1, key: ->(run_id) { "integration_check:#{Run.find(run_id).parameters['integration']}" }, duration: 15.minutes

    # Tells an open Settings page how the test ended, whichever way it ended.
    def perform(run_id)
      super
    ensure
      integration = @integration || (@run && Integration.find_by(provider: @run.parameters["integration"]))
      integration&.reload&.then { Turbo::StreamsChannel.broadcast_replace_to(_1, :check, target: ActionView::RecordIdentifier.dom_id(_1, :check), partial: "integrations/check", locals: { integration: _1 }) }
    end

    def secrets_for(run)
      integration = integration_for(run)
      cannot_start(run, integration, "#{integration.label} has no saved credential") unless integration.set_up?

      @credential = integration.credential
      integration.catalog.checker.secrets(@credential, integration.catalog.secret.name)
    rescue CredentialBox::Unreadable
      cannot_start(run, integration, "The saved credential can't be opened with this worker's key: save it again")
    end

    def execute(run, log)
      integration = integration_for(run)
      log.console("Testing #{integration.label}")
      outcome = Integrations::Check.for(integration, credential: @credential, log:, beat: -> { run.beat! }).call
      passed = integration.record_check!(run:, results: outcome.results, expires_at: outcome.expires_at)
      failures = outcome.results.count { !_1["ok"] }
      raise Runs::Failure.new("check_failed", "#{failures} of #{outcome.results.size} checks failed") unless passed
    end

    private

    def cannot_start(run, integration, message)
      integration.record_check!(run:, results: [ { "ok" => false, "text" => message } ])
      raise Runs::Failure.new("error", message)
    end

    def integration_for(run) = @integration ||= Integration.find_by!(provider: run.parameters.fetch("integration"))
  end
end

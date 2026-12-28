module Integrations
  # A connection test for one provider (FR-S.5), run on the worker by Runs::IntegrationCheckJob. Each check proves the
  # integration works or, where the provider can show it, that it has no more access than it needs (NFR-1). Results
  # are written to the run log as they come and kept on the integration, masked: a provider's error text could echo
  # what it was sent.
  class Check
    Outcome = Data.define(:results, :expires_at)

    def self.for(integration, credential:, log:, beat: -> { }) = integration.catalog.checker.new(integration, credential:, log:, beat:)

    # The values the run log must mask for this credential (RunJob#secrets_for): the credential itself, by default.
    def self.secrets(credential, name) = { name => credential }

    def initialize(integration, credential:, log:, beat: -> { })
      @integration = integration
      @settings = integration.settings
      @credential = credential
      @log = log
      @beat = beat
      @results = []
      @expires_at = nil
    end

    # Never raises: an unexpected error is a failed check too, named by its class only, so Settings never keeps showing
    # an old pass for a test that broke (review R73-2).
    def call
      checks
      Outcome.new(results: @results, expires_at: @expires_at)
    rescue Stop
      Outcome.new(results: @results, expires_at: @expires_at)
    rescue Http::Unreachable => e
      record(false, e.message, unreachable: true)
      Outcome.new(results: @results, expires_at: @expires_at)
    rescue StandardError => e
      Rails.logger.error("[integrations] #{@integration.provider} test stopped: #{e.class}")
      Rails.error.report(e, handled: true, source: "integrations", context: { provider: @integration.provider })
      record(false, "The test stopped on an unexpected error (#{e.class})")
      Outcome.new(results: @results, expires_at: @expires_at)
    end

    private

    class Stop < StandardError; end

    def checks = raise(NotImplementedError)

    # fields: what the check found, kept with its result (a Cloudflare zone's name and ID): strings, or hashes of them,
    # masked like the text since a provider's answer could echo what it was sent.
    def passed(text, fields = {}) = record(true, text, fields)

    def failed(text) = record(false, text)

    # A failure that doesn't fail the test (Integration.passed?): only the feature that needs it is refused.
    def optional_failed(text, fields = {}) = record(false, text, fields, optional: true)

    # A failure later checks can't go on from.
    def stop(text)
      failed(text)
      raise Stop
    end

    # unreachable: it got no answer, which says nothing about the credential's access (Integration#worked_since_test?).
    def record(ok, text, fields = {}, optional: false, unreachable: false)
      text = @log.mask(text.to_s)
      @log.console("#{ok ? 'OK' : (optional ? 'NOT AVAILABLE' : 'FAILED')}: #{text}")
      @results << { "ok" => ok, "text" => text, **masked(fields), **(optional ? { "optional" => true } : {}), **(unreachable ? { "unreachable" => true } : {}) }
      @beat.call
    end

    def masked(value) = value.is_a?(Hash) ? value.transform_values { masked(_1) } : @log.mask(value.to_s)

    def http = @http ||= Http.new(beat: @beat)

    # A secret the test obtains on the way (an access token, a session cookie): masked from here on (review R73-10).
    def secret(name, value)
      @log.add_secret(name, value) if value.to_s.length >= RunLog::Masker::MIN_LENGTH
      value
    end

    # The provider's own words for a refusal, short.
    def said(response, *path)
      message = path.any? ? response.json.dig(*path) : nil
      [ "HTTP #{response.status}", (@log.mask(message.to_s).first(200) if message.present?) ].compact.join(": ")
    rescue Http::Unreachable, TypeError
      "HTTP #{response.status}"
    end
  end
end

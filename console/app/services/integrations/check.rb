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

    def call
      checks
      Outcome.new(results: @results, expires_at: @expires_at)
    rescue Http::Unreachable, Stop => e
      record(false, e.message) unless e.is_a?(Stop)
      Outcome.new(results: @results, expires_at: @expires_at)
    end

    private

    class Stop < StandardError; end

    def checks = raise(NotImplementedError)

    def passed(text) = record(true, text)

    def failed(text) = record(false, text)

    # A failure later checks can't go on from.
    def stop(text)
      failed(text)
      raise Stop
    end

    def record(ok, text)
      text = @log.mask(text.to_s)
      @log.console("#{ok ? 'OK' : 'FAILED'}: #{text}")
      @results << { "ok" => ok, "text" => text }
      @beat.call
    end

    def http = @http ||= Http.new

    # The provider's own words for a refusal, short.
    def said(response, *path)
      message = path.any? ? response.json.dig(*path) : nil
      [ "HTTP #{response.status}", message.presence&.to_s&.first(200) ].compact.join(": ")
    rescue JSON::ParserError, TypeError
      "HTTP #{response.status}"
    end
  end
end

# Error reporting to Sentry (ADR 0016): on only when SENTRY_DSN is set, so never in development, test or CI.
# Errors only (no tracing, profiling or logs), without personal data: send_default_pii stays off, so Sentry gets no
# IP address, cookies, request body or user details, and sentry-rails filters parameters with
# config.filter_parameters. Unhandled request and job errors are caught by sentry-rails; errors the app handles
# itself are sent with Rails.error.report. ErrorReportLimit caps each kind of error at 10 an hour per process.
#
# Exception messages are withheld: the worker talks to providers with their credentials, and the console's own log
# already records only an error's class for that reason (ADR 0003). Sentry gets the class and the backtrace.
if ENV["SENTRY_DSN"].present?
  Sentry.init do |config|
    config.dsn = ENV["SENTRY_DSN"]
    config.environment = ENV["SENTRY_ENVIRONMENT"].presence || Rails.env
    config.release = ENV["APP_REVISION"].presence
    config.send_default_pii = false
    config.include_local_variables = false
    config.traces_sample_rate = nil
    config.rails.register_error_subscriber = true
    config.before_send = lambda do |event, hint|
      event = ErrorReportLimit.filter(event, hint)
      event&.exception&.values&.each { |value| value.value = "(message withheld)" }
      event
    end
  end
end

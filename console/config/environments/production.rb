require "active_support/core_ext/integer/time"

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # Code is not reloaded between requests.
  config.enable_reloading = false

  # Eager load code on boot for better performance and memory savings (ignored by Rake tasks).
  config.eager_load = true

  # Full error reports are disabled.
  config.consider_all_requests_local = false

  # Turn on fragment caching in view templates.
  config.action_controller.perform_caching = true

  # Cache assets for far-future expiry since they are all digest stamped.
  config.public_file_server.headers = { "cache-control" => "public, max-age=#{1.year.to_i}" }

  # Enable serving of images, stylesheets, and JavaScripts from an asset server.
  # config.asset_host = "http://assets.example.com"

  # All access comes through the Cloudflare tunnel and kamal-proxy, which terminates TLS (ADR 0011).
  config.assume_ssl = true

  # Only the two hops in front of the console may say who the visitor is: TRUSTED_PROXIES lists the kamal network's
  # subnet and the tunnel connector's address on lb (lib/trusted_proxies.rb).
  require Rails.root.join("lib/trusted_proxies").to_s
  if (proxies = TrustedProxies.parse(ENV["TRUSTED_PROXIES"]))
    config.action_dispatch.trusted_proxies = proxies
  end

  # Force all access to the app over SSL, use Strict-Transport-Security, and use secure cookies.
  config.force_ssl = true

  # Log to STDOUT with the current request id as a default log tag.
  config.log_tags = [ :request_id ]
  config.logger   = ActiveSupport::TaggedLogging.logger(STDOUT)

  # Change to "debug" to log everything (including potentially personally-identifiable information!).
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")

  # Prevent health checks from clogging up the logs.
  config.silence_healthcheck_path = "/up"

  # Don't log any deprecations.
  config.active_support.report_deprecations = false

  # Replace the default in-process memory cache store with a durable alternative.
  config.cache_store = :solid_cache_store

  # Replace the default in-process and non-durable queuing backend for Active Job.
  config.active_job.queue_adapter = :solid_queue
  config.solid_queue.connects_to = { database: { writing: :queue } }
  # A stopping worker finishes its current run (P1-DEPLOY). config/deploy.yml sets this below Docker's stop timeout.
  config.solid_queue.shutdown_timeout = Integer(ENV.fetch("SOLID_QUEUE_SHUTDOWN_TIMEOUT", "10680")).seconds

  # Ignore bad email addresses and do not raise email delivery errors.
  # Set this to true and configure the email server for immediate delivery to raise delivery errors.
  # config.action_mailer.raise_delivery_errors = false

  # Set host to be used by links generated in mailer templates.
  config.action_mailer.default_url_options = { host: ENV.fetch("APP_HOST", "localhost"), protocol: "https" }

  # Alerts (P1-DEPLOY, NFR-3) go out by SMTP, Amazon SES's to start, from the worker only: SMTP_PASSWORD is a worker
  # secret (config/deploy.yml). Without SMTP_ADDRESS no mail is sent and alerts reach the log only (Alerts).
  config.action_mailer.raise_delivery_errors = true
  if ENV["SMTP_ADDRESS"].present?
    config.action_mailer.delivery_method = :smtp
    config.action_mailer.smtp_settings = {
      address: ENV["SMTP_ADDRESS"], port: Integer(ENV.fetch("SMTP_PORT", "587")), user_name: ENV["SMTP_USERNAME"],
      password: ENV["SMTP_PASSWORD"], authentication: :login, enable_starttls: true, open_timeout: 10, read_timeout: 10
    }
  else
    config.action_mailer.perform_deliveries = false
  end

  # Enable locale fallbacks for I18n (makes lookups for any locale fall back to
  # the I18n.default_locale when a translation cannot be found).
  config.i18n.fallbacks = true

  # Do not dump schema after migrations.
  config.active_record.dump_schema_after_migration = false

  # Only use :id for inspections in production.
  config.active_record.attributes_for_inspect = [ :id ]

  # Only answer for the console's own names (DNS rebinding protection): APP_HOST, the name behind
  # Cloudflare Access, and ORIGIN_HOST, the tunnel's origin. /up answers on any host, because
  # kamal-proxy checks it on the container's own address. Without APP_HOST the app refuses to boot,
  # rather than answering for any host (R62-3); only the image build runs without it.
  if ENV["APP_HOST"].present?
    config.hosts.concat([ ENV["APP_HOST"], ENV["ORIGIN_HOST"] ].compact_blank)
    config.host_authorization = { exclude: ->(request) { request.path == "/up" } }
  elsif !ENV["SECRET_KEY_BASE_DUMMY"]
    raise "Set APP_HOST: the console answers only for its own name in production"
  end
end

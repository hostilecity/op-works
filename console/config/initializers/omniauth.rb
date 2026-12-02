# Operator sign-in with Google (FR-S.3, ADR 0006), as in fleet-cmdb. The request phase is POST-only with Rails CSRF
# protection (omniauth-rails_csrf_protection); OmniAuth validates `state` on the callback, and omniauth-google-oauth2
# validates the ID token.
test_value = ->(name) { "EXAMPLE-#{name}" unless Rails.env.production? } # development and tests never contact Google

Rails.application.config.middleware.use OmniAuth::Builder do
  provider :google_oauth2, ENV.fetch("GOOGLE_CLIENT_ID") { test_value.("client-id") }, ENV.fetch("GOOGLE_CLIENT_SECRET") { test_value.("client-secret") },
           scope: "openid,email,profile", prompt: "select_account", skip_jwt: false
end

OmniAuth.config.allowed_request_methods = [ :post ]
OmniAuth.config.logger = Rails.logger

Rails.application.config.after_initialize do
  # Callbacks always go to the console's own name over HTTPS in production, whatever the request said.
  OmniAuth.config.full_host = "https://#{ENV.fetch('APP_HOST')}" if Rails.env.production? && ENV["APP_HOST"].present?

  # The worker (CONSOLE_ROLE=worker) signs no one in and has no Google settings.
  if Rails.env.production? && !ENV["SECRET_KEY_BASE_DUMMY"] && ENV["CONSOLE_ROLE"] != "worker" && (ENV["GOOGLE_CLIENT_ID"].blank? || ENV["GOOGLE_CLIENT_SECRET"].blank?)
    raise "Set GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET for operator sign-in"
  end
end

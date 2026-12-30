# Operator sign-in with Google (FR-S.3, ADR 0006), as in Fleet Security. The request phase is POST-only with Rails CSRF
# protection (omniauth-rails_csrf_protection); OmniAuth validates `state` on the callback, and omniauth-google-oauth2
# validates the ID token.
# Placeholders outside production. Tests use OmniAuth's test mode (spec/support/sign_in.rb); development does too unless
# real Google credentials are set (below).
test_value = ->(name) { "EXAMPLE-#{name}" unless Rails.env.production? }

Rails.application.config.middleware.use OmniAuth::Builder do
  provider :google_oauth2, ENV.fetch("GOOGLE_CLIENT_ID") { test_value.("client-id") }, ENV.fetch("GOOGLE_CLIENT_SECRET") { test_value.("client-secret") },
           scope: "openid,email,profile", prompt: "select_account", skip_jwt: false
end

OmniAuth.config.allowed_request_methods = [ :post ]
OmniAuth.config.logger = Rails.logger

# Development without GOOGLE_CLIENT_ID (R67-8): "Sign in with Google" signs in as DEV_OPERATOR_EMAIL
# (dev@example.com unless set) without leaving the machine. It goes through the same checks as a real sign-in, so the
# address must be on the allowlist (bin/rails operators:allow EMAIL=dev@example.com). Never outside development.
if Rails.env.development? && ENV["GOOGLE_CLIENT_ID"].blank?
  OmniAuth.config.test_mode = true
  OmniAuth.config.before_request_phase do |_env|
    email = ENV.fetch("DEV_OPERATOR_EMAIL", "dev@example.com")
    uid = "dev-#{Digest::SHA256.hexdigest(email).first(16)}"
    OmniAuth.config.mock_auth[:google_oauth2] = OmniAuth::AuthHash.new(
      provider: "google_oauth2", uid:, info: { email:, name: "Development Operator" },
      extra: { id_info: { "sub" => uid, "email" => email, "email_verified" => true, "iat" => Time.now.to_i } }
    )
  end
end

Rails.application.config.after_initialize do
  # Callbacks always go to the console's own name over HTTPS in production, whatever the request said.
  OmniAuth.config.full_host = "https://#{ENV.fetch('APP_HOST')}" if Rails.env.production? && ENV["APP_HOST"].present?

  # The worker (CONSOLE_ROLE=worker) signs no one in and has no Google settings.
  if Rails.env.production? && !ENV["SECRET_KEY_BASE_DUMMY"] && ENV["CONSOLE_ROLE"] != "worker" && (ENV["GOOGLE_CLIENT_ID"].blank? || ENV["GOOGLE_CLIENT_SECRET"].blank?)
    raise "Set GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET for operator sign-in"
  end
end

# Google sign-in in tests (P1-ACCESS): OmniAuth test mode, so no request leaves the test process. Ported from Fleet Security.
module SignInHelpers
  def google_auth(email: "operator@example.com", uid: "1000000000001", verified: true, sub: uid, id_info: true, name: "Example Operator", issued_at: Time.now)
    claims = { "iss" => "https://accounts.google.com", "aud" => "EXAMPLE-client-id", "sub" => sub, "email" => email, "email_verified" => verified, "iat" => issued_at.to_i }
    OmniAuth::AuthHash.new(
      provider: "google_oauth2", uid:,
      info: { email:, name: },
      credentials: { token: "ya29.EXAMPLE-access-token", refresh_token: "1//EXAMPLE-refresh-token", expires_at: 1.hour.from_now.to_i },
      extra: id_info ? { id_token: "eyJEXAMPLE.id-token.signature", id_info: claims } : {}
    )
  end

  # Signs in through the real OAuth routes with a mocked Google response.
  def sign_in_with_google(params: {}, **options)
    OmniAuth.config.mock_auth[:google_oauth2] = google_auth(**options)
    post "/auth/google_oauth2", params: params
    follow_redirect! # to the callback, which OmniAuth answers with the mock
  end

  def allow_operator(email) = OperatorAllowlistEntry.allow!(email)

  def sign_in_operator(email: "operator@example.com")
    allow_operator(email) unless OperatorAllowlistEntry.allowed?(email)
    sign_in_with_google(email:)
  end

  # Everything the app logged while the block ran.
  def captured_log
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    logger.level = :debug
    Rails.logger.broadcast_to(logger)
    yield
    io.string
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end
end

# Pages as the signed-in operator@example.com: tag a group :signed_in.
RSpec.shared_context "signed in operator" do
  let(:operator) { Operator.find_by!(email: "operator@example.com") }

  before { sign_in_operator }
end

RSpec.configure do |config|
  config.include SignInHelpers
  config.include_context "signed in operator", :signed_in
  config.before(:suite) { OmniAuth.config.test_mode = true }
  config.after { OmniAuth.config.mock_auth[:google_oauth2] = nil }
end

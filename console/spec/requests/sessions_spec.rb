require "rails_helper"

# Operator sign-in (P1-ACCESS, FR-S.3, ADR 0006; mockup signin.html). Ported from Fleet Security.
RSpec.describe "Operator sign-in", type: :request do
  COOKIE = "_homelab_console_session".freeze

  def page = Nokogiri::HTML(response.body)

  before { allow_operator("operator@example.com") }

  it "shows the sign-in page with a Google button that POSTs, and no password field" do
    get sign_in_path
    expect(response).to have_http_status(:ok)
    expect(page.at_css("h1").text).to eq("Sign in")
    form = page.at_css("form[action='/auth/google_oauth2'][method=post]")
    expect(form.text).to include("Sign in with Google")
    expect(page.css("input[type=password]")).to be_empty
    # The mark beside the name, decorative (empty alt); the favicons, versioned (owner, 2026-12-06).
    expect(page.at_css("section > div img[alt='']")["src"]).to eq("/icon.svg?v=#{ApplicationHelper::ICON_VERSION}")
    expect(page.css("link[rel~=icon], link[rel=apple-touch-icon]").map { _1["href"] })
      .to eq(%w[/icon.svg /icon.png /apple-touch-icon.png].map { "#{_1}?v=#{ApplicationHelper::ICON_VERSION}" })
  end

  it "ships the favicons: the mark, not Rails' placeholder, and an opaque touch icon for iOS" do
    %w[icon.svg icon.png apple-touch-icon.png favicon.ico].each { expect(Rails.public_path.join(_1)).to be_file }
    expect(Rails.public_path.join("icon.svg").read).to include("#1967d2")
    expect(Rails.public_path.join("apple-touch-icon.png").binread[25].ord).to eq(2) # PNG colour type 2: RGB, no alpha
  end

  it "can be installed as an app: a manifest fetched with Cloudflare Access's cookie, its icons the right size and version" do
    get sign_in_path
    link = page.at_css("link[rel=manifest]")
    expect([ link["href"], link["crossorigin"] ]).to eq([ "/manifest.json?v=#{ApplicationHelper::ICON_VERSION}", "use-credentials" ])
    manifest = JSON.parse(Rails.public_path.join("manifest.json").read)
    expect(manifest).to include("id" => "/", "start_url" => "/", "scope" => "/", "display" => "standalone", "name" => "Homelab Cloud")
    manifest["icons"].each do |icon|
      path, version = icon["src"].split("?v=")
      expect(version).to eq(ApplicationHelper::ICON_VERSION.to_s), icon["src"]
      width, height = Rails.public_path.join(path.delete_prefix("/")).binread[16, 8].unpack("N2")
      expect("#{width}x#{height}").to eq(icon["sizes"]), icon["src"]
    end
    expect(manifest["icons"].map { _1["sizes"] }).to include("192x192", "512x512")
  end

  it "signs in an allowlisted, verified Google account and shows it in the account menu" do
    sign_in_with_google
    expect(response).to redirect_to(root_path)
    expect(flash[:notice]).to eq("Signed in as operator@example.com.")
    follow_redirect!
    expect(page.at_css("summary[aria-label='Account: operator@example.com']").text.strip).to eq("E")
    home = page.at_css("header a[href='/']") # the mark and the name link home; there's no menu button (owner, 2026-12-12)
    expect([ home.text.strip, home.at_css("img")["src"] ]).to eq([ "Homelab Cloud", "/icon.svg?v=#{ApplicationHelper::ICON_VERSION}" ])
    expect(page.at_css("header button[aria-label='Main menu']")).to be_nil
    expect(page.text).to include("Second factor not set up")

    expect(Operator.sole).to have_attributes(google_uid: "1000000000001", email: "operator@example.com", name: "Example Operator", last_signed_in_at: be_present)
  end

  it "sends a signed-in visitor on from the sign-in page" do
    sign_in_with_google
    get sign_in_path
    expect(response).to redirect_to(root_path)
  end

  it "returns to the page asked for before sign-in, but only a path on this site" do
    get "/instances?project=fleet"
    expect(response).to redirect_to(sign_in_path)
    sign_in_with_google
    expect(response).to redirect_to("/instances?project=fleet")
  end

  describe "which paths are kept for after sign-in (safe_return_path?)" do
    def safe?(path) = ApplicationController.new.send(:safe_return_path?, path)

    it "keeps a path on this site" do
      expect(safe?("/instances?project=fleet")).to be(true)
      expect(safe?("/")).to be(true)
    end

    it "refuses another site, a scheme, a backslash trick, the sign-in round trip itself and anything long" do
      [ "//evil.example/x", "/\\evil.example/x", "/\\/evil.example", "https://evil.example/", "evil.example/x",
        "/sign_in", "/sign_in?x=1", "/auth/google_oauth2/callback", "/#{'a' * 512}", nil, 42 ].each do |path|
        expect(safe?(path)).to be(false), path.inspect
      end
    end
  end

  it "keeps one record per Google account across sign-ins" do
    2.times { sign_in_with_google }
    expect(Operator.count).to eq(1)
  end

  describe "refusals (no record is created)" do
    {
      "an email not on the allowlist" => { email: "stranger@example.com" },
      "an email Google has not verified" => { verified: false },
      "a missing email_verified claim" => { verified: nil },
      "an ID token for another account" => { sub: "2000000000002" },
      "a response without an ID token" => { id_info: false }
    }.each do |label, options|
      it "refuses #{label} with the same message" do
        sign_in_with_google(**options)
        expect(response).to redirect_to(sign_in_path)
        expect(flash[:alert]).to eq(SessionsController::REFUSED)
        expect(Operator.count).to eq(0)
        follow_redirect!
        expect(page.at_css("[role=alert]").text).to include("That Google account is not allowed to sign in.")
        get "/"
        expect(response).to redirect_to(sign_in_path)
      end
    end

    it "matches the allowlist case-insensitively" do
      sign_in_with_google(email: "Operator@Example.COM")
      expect(response).to redirect_to(root_path)
    end

    it "handles a failed Google round trip" do
      OmniAuth.config.mock_auth[:google_oauth2] = :access_denied
      post "/auth/google_oauth2"
      follow_redirect! # callback -> /auth/failure
      follow_redirect! if response.redirect? && response.location.include?("/auth/failure")
      expect(response).to redirect_to(sign_in_path)
      expect(flash[:alert]).to eq("Sign-in with Google did not complete.")
      expect(Operator.count).to eq(0)
    end
  end

  describe "the OAuth request phase" do
    it "is POST-only (no sign-in by a plain link or GET)" do
      get "/auth/google_oauth2"
      expect(response).to have_http_status(:not_found)
    end

    it "requires the CSRF token from the sign-in page (omniauth-rails_csrf_protection)" do
      # Test mode skips OmniAuth's request validation, so run the real request phase. It only builds the redirect to
      # Google; nothing leaves the process.
      OmniAuth.config.test_mode = false
      ActionController::Base.allow_forgery_protection = true

      post "/auth/google_oauth2"
      expect(response.location).to start_with("/auth/failure").and include("InvalidAuthenticityToken")

      get "/sign_in"
      token = response.body[/name="authenticity_token" value="([^"]+)"/, 1]
      post "/auth/google_oauth2", params: { authenticity_token: token }
      expect(response.location).to start_with("https://accounts.google.com/o/oauth2/auth")
      expect(Rack::Utils.parse_query(URI(response.location).query)).to include("state" => be_present, "scope" => "openid email profile")
    ensure
      ActionController::Base.allow_forgery_protection = false
      OmniAuth.config.test_mode = true
    end
  end

  describe "sessions" do
    it "lets two allowlisted operators sign in independently" do
      allow_operator("second@example.com")
      first = open_session
      second = open_session
      OmniAuth.config.mock_auth[:google_oauth2] = google_auth
      first.post "/auth/google_oauth2"
      first.follow_redirect!
      OmniAuth.config.mock_auth[:google_oauth2] = google_auth(email: "second@example.com", uid: "1000000000002", name: "Second")
      second.post "/auth/google_oauth2"
      second.follow_redirect!

      first.get "/"
      second.get "/"
      expect(first.response.body).to include("Account: operator@example.com")
      expect(second.response.body).to include("Account: second@example.com")
      expect(Operator.pluck(:email)).to contain_exactly("operator@example.com", "second@example.com")
    end

    it "signs out" do
      sign_in_with_google
      delete "/sign_out"
      expect(response).to redirect_to(sign_in_path)
      expect(flash[:notice]).to eq("Signed out.")
      get "/"
      expect(response).to redirect_to(sign_in_path)
    end

    it "revokes the session on sign-out, so a saved copy of the cookie no longer works" do
      sign_in_with_google
      saved_cookie = cookies[COOKIE]
      get "/"
      expect(response).to have_http_status(:ok)

      delete "/sign_out"
      expect(OperatorSession.sole.revoked_at).to be_present
      cookies[COOKIE] = saved_cookie # replay the pre-sign-out cookie
      get "/"
      expect(response).to redirect_to(sign_in_path)
      follow_redirect!
      expect(page.text).to include("Your session has ended. Sign in again.")
    end

    it "stores only a digest of the session token" do
      sign_in_with_google
      record = OperatorSession.sole
      expect(record.token_digest).to match(/\A\h{64}\z/)
      expect(cookies[COOKIE]).not_to include(record.token_digest)
    end

    it "clears an operator's unusable sessions at the next sign-in" do
      sign_in_with_google
      delete "/sign_out"
      sign_in_with_google
      expect(OperatorSession.count).to eq(1)
      expect(OperatorSession.sole.revoked_at).to be_nil
    end

    it "ends after the idle timeout" do
      sign_in_with_google
      travel(Rails.configuration.x.sessions.idle_timeout - 1.minute) { get "/" }
      expect(response).to have_http_status(:ok)
      travel(2 * Rails.configuration.x.sessions.idle_timeout) { get "/" }
      expect(response).to redirect_to(sign_in_path)
    end

    it "ends after the absolute timeout even when active" do
      sign_in_with_google
      step = Rails.configuration.x.sessions.idle_timeout - 1.minute
      elapsed = 0.seconds
      while elapsed < Rails.configuration.x.sessions.absolute_timeout - step
        elapsed += step
        travel_to(elapsed.from_now) { get "/" }
        expect(response).to have_http_status(:ok)
        travel_back
      end
      travel_to((Rails.configuration.x.sessions.absolute_timeout + 1.minute).from_now) { get "/" }
      expect(response).to redirect_to(sign_in_path)
    end

    it "signs an operator out on the next request once they leave the allowlist" do
      sign_in_with_google
      get "/"
      expect(response).to have_http_status(:ok)
      OperatorAllowlistEntry.disallow!("operator@example.com")
      get "/"
      expect(response).to redirect_to(sign_in_path)
    end

    it "starts a new session at sign-in, so a session planted before it is not reused (session fixation)" do
      get "/instances" # writes return_to, so the session exists before sign-in
      planted = session.id.to_s
      expect(planted).to be_present
      sign_in_with_google
      expect(session.id.to_s).to be_present
      expect(session.id.to_s).not_to eq(planted)
    end

    it "revokes the earlier session when signing in again from the same browser" do
      sign_in_with_google
      first = OperatorSession.sole
      sign_in_with_google
      expect(OperatorSession.exists?(first.id)).to be(false) # revoked, then cleared by the new sign-in
      expect(OperatorSession.sole.revoked_at).to be_nil
    end

    it "revokes the session when a later sign-in in the same browser is refused" do
      sign_in_with_google
      sign_in_with_google(email: "stranger@example.com")
      expect(OperatorSession.sole.revoked_at).to be_present
      get "/"
      expect(response).to redirect_to(sign_in_path)
    end
  end

  it "never logs OAuth tokens, the authorization code, state, or the session cookie" do
    log = captured_log do
      OmniAuth.config.mock_auth[:google_oauth2] = google_auth
      post "/auth/google_oauth2"
      get response.location, params: { code: "EXAMPLE-oauth-code-4/0Ab", state: "EXAMPLE-oauth-state-123" }
      follow_redirect!
    end
    expect(log).to include("SessionsController#create")
    [ "ya29.EXAMPLE-access-token", "1//EXAMPLE-refresh-token", "eyJEXAMPLE.id-token.signature",
      "EXAMPLE-oauth-code-4/0Ab", "EXAMPLE-oauth-state-123", cookies[COOKIE] ].each do |secret|
      expect(log).not_to include(secret)
    end
  end
end

require "rails_helper"

# Your account's second factor (P1-ACCESS, FR-S.2, ADR 0006; mockup account.html): setting up after a fresh Google
# sign-in, the key and recovery codes shown once, moving to a new phone, and new recovery codes. Ported from Fleet Security.
RSpec.describe "Your second factor", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def shown_key = page.at_css("#totp_key").text.delete(" ")

  def shown_codes = page.css("#recovery_codes li").map(&:text)

  def fresh_google_sign_in(**options)
    OmniAuth.config.mock_auth[:google_oauth2] = google_auth(**options)
    post "/auth/google_oauth2", params: { intent: "second_factor" }
    follow_redirect!
  end

  it "says there is none yet and how to set one up, without the reset help that does not apply yet" do
    get account_path
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to eq("no-store")
    expect(page.at_css("h1").text).to eq("Your account")
    expect(page.text).to include("operator@example.com", "Not set up", "ends after 2 hours idle or 12 hours")
    expect(page.text).not_to include("second_factor:reset")
    expect(page.at_css("a.btn[href='#{setup_second_factor_path}']").text).to eq("Set up an authenticator app")
  end

  it "sets up: the key once as a server-drawn QR code and text, then 10 recovery codes once, with the factor already on" do
    get setup_second_factor_path # just signed in, so the Google sign-in is fresh
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to eq("no-store")
    expect(page.at_css('meta[name="turbo-cache-control"]')["content"]).to eq("no-cache")
    key = shown_key
    expect(key).to match(/\A[A-Z2-7]{32}\z/)
    expect(page.at_css("svg.qr path")["d"]).to start_with("M4 4h7v1h-7z") # the finder pattern's top edge, drawn here
    expect(page.css("[style], img[src^=http], script[src^=http]")).to be_empty

    post setup_second_factor_path, params: { second_factor_code: "000000" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#second_factor_code_error").text).to include("That code doesn't match")
    expect(shown_key).to eq(key) # the same key, so the phone that scanned it still works
    expect(operator.reload.second_factor).to be_nil

    post setup_second_factor_path, params: { second_factor_code: totp_code(key) }
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to eq("no-store")
    expect(page.text).to include("Second factor is on")
    codes = shown_codes
    expect(codes.size).to eq(10)
    expect(codes).to all(match(/\A[2-9A-HJKMNP-TV-Z]{5}-[2-9A-HJKMNP-TV-Z]{5}\z/))
    expect(operator.reload.second_factor.secret).to eq(key)
    expect(response.body).not_to include(key) # nor anywhere later

    get account_path
    expect(page.text).to include("On: authenticator app", "10 of 10 recovery codes left")
    expect(page.text).to include("bin/rails second_factor:reset EMAIL=operator@example.com")
    expect(page.text).not_to include(*codes)
  end

  it "shows a new key each time the page is shown, so a key is shown only once" do
    get setup_second_factor_path
    first = shown_key
    get setup_second_factor_path
    expect(shown_key).not_to eq(first)
    post setup_second_factor_path, params: { second_factor_code: totp_code(first) }
    expect(response).to have_http_status(:unprocessable_content)
  end

  describe "the fresh Google sign-in" do
    before { travel 11.minutes }

    it "asks for one when the session's sign-in is older than 10 minutes, then shows the key" do
      get setup_second_factor_path
      button = page.at_css("form[action='/auth/google_oauth2']")
      expect(button.at_css("input[name=intent]")["value"]).to eq("second_factor")
      expect(button.at_css("input[name=login_hint]")["value"]).to eq("operator@example.com")
      expect(page.at_css("#totp_key")).to be_nil

      session_id = OperatorSession.sole.id
      fresh_google_sign_in
      expect(response).to redirect_to(setup_second_factor_path)
      expect(OperatorSession.sole).to have_attributes(id: session_id, google_authenticated_at: be_within(1.second).of(Time.current)) # the same session
      follow_redirect!
      expect(shown_key).to be_present
    end

    it "does not count a sign-in for another account, an ID token that is not fresh, or a refused sign-in" do
      allow_operator("other.person@example.com")
      fresh_google_sign_in(email: "other.person@example.com", uid: "1000000000077")
      expect(response).to redirect_to(setup_second_factor_path)
      expect(flash[:alert]).to eq("That was a different Google account (other.person@example.com). Sign in again as operator@example.com.")

      fresh_google_sign_in(issued_at: 11.minutes.ago)
      expect(flash[:alert]).to eq("The Google sign-in did not count. Sign in again as operator@example.com.")

      fresh_google_sign_in(verified: false)
      expect(flash[:alert]).to eq("The Google sign-in did not count. Sign in again as operator@example.com.")

      get setup_second_factor_path
      expect(page.at_css("#totp_key")).to be_nil
      expect(Operator.pluck(:email)).to eq([ "operator@example.com" ]) # the other account was never signed in
    end

    it "runs out 10 minutes after the sign-in, even with the page open" do
      fresh_google_sign_in
      get setup_second_factor_path
      key = shown_key
      travel 10.minutes
      post setup_second_factor_path, params: { second_factor_code: totp_code(key) }
      expect(response).to redirect_to(setup_second_factor_path)
      expect(flash[:alert]).to include("ran out")
      expect(operator.reload.second_factor).to be_nil
    end
  end

  it "is an ordinary sign-in when the round trip has no live session" do
    delete sign_out_path
    fresh_google_sign_in
    expect(response).to redirect_to(root_path)
  end

  describe "with a second factor" do
    let!(:enrolment) { enrol_second_factor(operator) }
    let(:secret) { enrolment.first }
    let(:recovery_codes) { enrolment.last }

    it "moves to a new phone: a current code, the fresh sign-in, the new key, and new recovery codes" do
      get setup_second_factor_path
      expect_second_factor_form(page.at_css("form[data-second-factor]"), "move to a new phone")
      expect(page.at_css("#totp_key")).to be_nil

      post verify_second_factor_path, params: { second_factor_code: "000000" }
      expect(response).to have_http_status(:forbidden)
      expect(page.text).to include("4 tries left")

      post verify_second_factor_path, params: { second_factor_code: recovery_codes.first }
      expect(response).to redirect_to(setup_second_factor_path)
      follow_redirect!
      expect(page.text).to include("Recovery code used. You have 9 left.")
      key = shown_key # signed in moments ago, so the sign-in is fresh

      post setup_second_factor_path, params: { second_factor_code: totp_code(key) }
      expect(page.text).to include("Moved to your new phone. The old app no longer works.")
      expect(shown_codes.size).to eq(10)
      expect(operator.reload.second_factor.secret).to eq(key)
    end

    it "asks for its own code to move to a new phone, even within the 8 hours" do
      SecondFactors.step_up(operator_session: OperatorSession.sole, code: totp_code(secret), purpose: "approve")
      get setup_second_factor_path
      expect(page.at_css("#totp_key")).to be_nil
      expect_second_factor_form(page.at_css("form[data-second-factor]"), "move to a new phone")
    end

    it "refuses to finish moving to a new phone if the step-up locked after the key was shown" do
      post verify_second_factor_path, params: { second_factor_code: totp_code(secret) }
      get setup_second_factor_path
      key = shown_key
      operator.second_factor.update!(locked_until: 15.minutes.from_now)
      post setup_second_factor_path, params: { second_factor_code: totp_code(key) }
      expect(response).to have_http_status(:too_many_requests)
      expect(page.text).to include("Too many wrong codes")
      expect(operator.second_factor.reload.secret).to eq(secret)
    end

    it "refuses to move to a new phone while locked" do
      5.times { |i| post verify_second_factor_path, params: { second_factor_code: "00000#{i}" } }
      expect(response).to have_http_status(:too_many_requests)
      expect(page.text).to include("Too many wrong codes")
      get setup_second_factor_path
      expect(page.text).to include("Too many wrong codes")
      expect(page.at_css("#totp_key")).to be_nil
    end

    it "checks the code and acts on it in one transaction holding the factor lock" do
      transactions = []
      record = ->(original, *args, **kwargs) { transactions << ActiveRecord::Base.connection.current_transaction; original.call(*args, **kwargs) }
      allow(SecondFactors).to receive(:step_up).and_wrap_original(&record)
      allow(SecondFactors).to receive(:approve_replacement!).and_wrap_original(&record)
      allow(SecondFactors).to receive(:replace_recovery_codes!).and_wrap_original(&record)

      post verify_second_factor_path, params: { second_factor_code: totp_code(secret) }
      travel 31.seconds
      post recovery_codes_path, params: { second_factor_code: totp_code(secret) }
      expect(response).to have_http_status(:ok)
      expect(transactions.size).to eq(4)
      # The check and the approval share the controller's transaction, opened before the step-up takes its locks.
      expect(transactions).to all(be_joinable)
      expect(transactions[0]).to equal(transactions[1])
      expect(transactions[2]).to equal(transactions[3])
    end

    it "draws a refusal only after the transaction holding the factor lock has ended (R67-9)" do
      open_at_render = []
      allow_any_instance_of(SecondFactorsController).to receive(:second_factor_refused).and_wrap_original do |original, *args|
        open_at_render << ActiveRecord::Base.connection.open_transactions
        original.call(*args)
      end
      post verify_second_factor_path, params: { second_factor_code: "000000" }
      post recovery_codes_path, params: { second_factor_code: "000000" }
      expect(response).to have_http_status(:forbidden)
      expect(open_at_render).to eq([ 1, 1 ]) # only the test's own transaction
    end

    it "makes new recovery codes after a code, and shows them once" do
      get new_recovery_codes_path
      expect(page.text).to include("You get 10 new codes, shown once. The old ones stop working.")
      SecondFactors.step_up(operator_session: OperatorSession.sole, code: totp_code(secret, offset: -1), purpose: "approve") # which doesn't count for this
      expect_second_factor_form(page.at_css("form[data-second-factor]"), "make new recovery codes")
      expect(SecondFactorRecoveryCode.pluck(:code_digest)).to match_array(recovery_codes.map { |code| SecondFactors::RecoveryCodes.digest(code) })

      post recovery_codes_path, params: { second_factor_code: totp_code(secret) }
      expect(response).to have_http_status(:ok)
      expect(page.text).to include("New recovery codes made. The old ones no longer work.")
      expect(shown_codes.size).to eq(10)
      expect(shown_codes.map { |code| code.delete("-") } & recovery_codes).to be_empty

      get account_path
      expect(page.text).to include("10 of 10 recovery codes left")
    end

    # The one place that shows the time left (owner, 2026-12-22).
    it "shows until when no code is needed, and asks again from now on when told to" do
      get account_path
      expect(page.at_css("#second_factor_session")).to be_nil
      SecondFactors.step_up(operator_session: OperatorSession.sole, code: totp_code(secret), purpose: "approve")
      get account_path
      expect(page.at_css("#second_factor_session").text.squish).to eq("No code needed until #{8.hours.from_now.utc.strftime('%-d %b %H:%M')} UTC Ask again now")
      post page.at_css("#second_factor_session form")["action"]
      expect(response).to redirect_to(account_path)
      expect(OperatorSession.sole.second_factor_valid_until).to be_nil
      get account_path
      expect(page.at_css("#second_factor_session")).to be_nil
    end

    # Setting up shares nothing with the 8 hours: an approved move is finished within 5 minutes.
    it "ends an approved move to a new phone after 5 minutes" do
      post verify_second_factor_path, params: { second_factor_code: totp_code(secret) }
      travel 6.minutes
      get setup_second_factor_path
      expect(page.at_css("#totp_key")).to be_nil
      expect(page.at_css("form[data-second-factor]")["action"]).to eq(verify_second_factor_path)
    end

    it "shows when recovery codes were used and when the factor is locked" do
      SecondFactorRecoveryCode.first.update!(used_at: Time.zone.parse("2026-11-08 12:40 UTC"))
      operator.second_factor.update!(locked_until: 10.minutes.from_now)
      get account_path
      expect(page.text).to include("9 of 10 recovery codes left. Last one used 8 Nov 12:40 UTC.", "Locked until")
    end
  end

  it "has nothing to replace without a second factor" do
    post verify_second_factor_path, params: { second_factor_code: "123456" }
    expect(response).to redirect_to(setup_second_factor_path)
    get new_recovery_codes_path
    expect(response).to redirect_to(account_path)
    post recovery_codes_path, params: { second_factor_code: "123456" }
    expect(response).to redirect_to(account_path)
  end

  it "shows only your own second factor; there is no page for another operator's" do
    other = create(:operator)
    enrol_second_factor(other)
    get account_path
    expect(page.text).to include("Not set up")
    expect(Rails.application.routes.routes.map { |route| route.path.spec.to_s.delete_suffix("(.:format)") }.grep(/account/)).to all(satisfy { |path| !path.include?(":") })
  end
end

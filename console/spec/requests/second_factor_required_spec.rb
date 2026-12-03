require "rails_helper"

# P1-ACCESS acceptance: an approval without a valid TOTP code, or with a reused one, is refused (FR-S.2, ADR 0006).
# Approvals arrive with P1-RUNS; each declares require_second_factor "approve". Until then they are tested through a
# controller that exists only in this spec, with routes appended for it. Ported from fleet-cmdb.
class ApprovalProbeController < ApplicationController
  require_second_factor "approve", only: :create
  require_second_factor "replace_recovery_codes", fresh: true, only: :fresh

  def form
    render inline: <<~ERB, layout: "application"
      <%= form_with url: "/approval-probe", method: :post do %><%= render "second_factors/prompt", result: second_factor_result %><% end %>
    ERB
  end

  def create = render(plain: "approved")

  def fresh = render(plain: "fresh")
end

RSpec.describe "Approvals need a second factor (require_second_factor)", type: :request do
  before(:all) do
    Rails.application.reload_routes_unless_loaded # routes load lazily; append to them, not before them
    routes = Rails.application.routes
    routes.disable_clear_and_finalize = true
    routes.draw do
      get "approval-probe", to: "approval_probe#form"
      post "approval-probe", to: "approval_probe#create"
      post "approval-probe/fresh", to: "approval_probe#fresh"
    end
  ensure
    routes.disable_clear_and_finalize = false
  end

  after(:all) { Rails.application.reload_routes! }

  let(:operator) { Operator.find_by!(email: "operator@example.com") }
  let(:secret) { @secret }

  def page = Nokogiri::HTML(response.body)

  before do
    sign_in_operator
    @secret = enrol_second_factor(operator).first
  end

  it "refuses an approval with no code: nothing is done, 403, and the page says why" do
    post "/approval-probe"
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include("approved")
    expect(page.at_css("h1").text).to eq("Nothing was done")
    expect(page.text).to include("type a code from your authenticator app")
    expect(response.headers["Cache-Control"]).to eq("no-store")
  end

  it "refuses an approval with a wrong code and says how many tries are left" do
    post "/approval-probe", params: { second_factor_code: "000000" }
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include("approved")
    expect(page.text).to include("That code didn't match. 4 tries left.")
  end

  it "refuses a code that was already used, even by another session of the same operator" do
    code = totp_code(secret)
    post "/approval-probe", params: { second_factor_code: code }
    expect(response.body).to eq("approved")

    post "/approval-probe/fresh", params: { second_factor_code: code }
    expect(response).to have_http_status(:forbidden)
    expect(page.text).to include("That code was already used.")

    other = open_session
    OmniAuth.config.mock_auth[:google_oauth2] = google_auth
    other.post "/auth/google_oauth2"
    other.follow_redirect!
    other.post "/approval-probe", params: { second_factor_code: code }
    expect(other.response).to have_http_status(:forbidden)
    expect(other.response.body).not_to include("approved")
  end

  it "approves with a right code, then for 5 minutes without one, in this session only" do
    post "/approval-probe", params: { second_factor_code: totp_code(secret) }
    expect(response.body).to eq("approved")

    travel 4.minutes
    post "/approval-probe"
    expect(response.body).to eq("approved")

    other = open_session
    OmniAuth.config.mock_auth[:google_oauth2] = google_auth
    other.post "/auth/google_oauth2"
    other.follow_redirect!
    other.post "/approval-probe"
    expect(other.response).to have_http_status(:forbidden) # a window on session A does not authorise session B

    travel 61.seconds # travel drops sub-seconds, so a second more than the window
    post "/approval-probe"
    expect(response).to have_http_status(:forbidden)
  end

  it "ends the window at sign-out" do
    post "/approval-probe", params: { second_factor_code: totp_code(secret) }
    delete sign_out_path
    sign_in_operator
    post "/approval-probe"
    expect(response).to have_http_status(:forbidden)
  end

  it "locks after 5 wrong codes with 429, and then refuses even a right code" do
    5.times { post "/approval-probe", params: { second_factor_code: "000000" } }
    expect(response).to have_http_status(:too_many_requests)
    expect(page.text).to include("Too many wrong codes. Try again at")
    post "/approval-probe", params: { second_factor_code: totp_code(secret) }
    expect(response).to have_http_status(:too_many_requests)
  end

  it "asks for a fresh code for an action declared fresh: true, even inside the window" do
    post "/approval-probe", params: { second_factor_code: totp_code(secret) }
    post "/approval-probe/fresh"
    expect(response).to have_http_status(:forbidden)
    travel 30.seconds
    post "/approval-probe/fresh", params: { second_factor_code: totp_code(secret) }
    expect(response.body).to eq("fresh")
  end

  it "refuses an operator with no second factor and links to setting one up" do
    SecondFactors.reset!(operator.email)
    post "/approval-probe", params: { second_factor_code: "123456" }
    expect(response).to have_http_status(:forbidden)
    expect(page.at_css("main a[href='#{account_path}']").text).to eq("Set up an authenticator app")
  end

  it "rejects an unknown purpose when the controller is defined" do
    expect { Class.new(ApplicationController) { require_second_factor "anything" } }.to raise_error(ArgumentError)
  end

  describe "the code box (second_factors/prompt)" do
    it "asks, then shows the window, then the lock, and the missing factor" do
      get "/approval-probe"
      box = page.at_css("form[method=post][action='/approval-probe']")
      expect(box.at_css("input[name=second_factor_code][autocomplete=one-time-code][required]")).to be_present
      expect(box.text).to include("this session isn't asked again for 5 minutes")

      post "/approval-probe", params: { second_factor_code: totp_code(secret) }
      get "/approval-probe"
      expect(page.at_css("form[method=post][action='/approval-probe'] [role=status]").text).to include("No code needed until #{5.minutes.from_now.utc.strftime('%-d %b %H:%M')} UTC")

      operator.second_factor.update!(locked_until: 15.minutes.from_now)
      get "/approval-probe"
      expect(page.at_css("form[method=post][action='/approval-probe'] [role=alert]").text).to include("Too many wrong codes")

      SecondFactors.reset!(operator.email)
      get "/approval-probe"
      expect(page.at_css("form[method=post][action='/approval-probe'] [role=alert]").text).to include("You have no second factor")
    end

    it "marks a wrong and a reused code, and a run-out window, in place" do
      allow_any_instance_of(ApprovalProbeController).to receive(:second_factor_refused) do |controller, _result|
        controller.render inline: '<%= render "second_factors/prompt", result: second_factor_result %>', status: :forbidden
      end
      post "/approval-probe", params: { second_factor_code: "000000" }
      expect(page.text).to include("That code didn't match. 4 tries left.")
      expect(page.at_css("input#second_factor_code")["aria-invalid"]).to eq("true")

      code = totp_code(secret)
      post "/approval-probe", params: { second_factor_code: code }
      post "/approval-probe/fresh", params: { second_factor_code: code }
      expect(page.text).to include("That code was already used")

      travel 5.minutes + 1.second
      get "/approval-probe"
      expect(page.text).not_to include("ran out") # only after a submit
      post "/approval-probe"
      expect(page.text).to include("Nothing was done: your 5-minute window ran out.")
    end
  end
end

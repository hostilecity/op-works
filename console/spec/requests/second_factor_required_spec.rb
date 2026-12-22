require "rails_helper"

# The step-up check (P1-ACCESS, CODE-DIALOG, FR-S.2, ADR 0006): an action that needs a code is refused without a valid one,
# with nothing done, for the code dialog's script and without it. Tested through a controller that exists only in this
# spec, with routes appended for it.
class ApprovalProbeController < ApplicationController
  cattr_accessor :done, default: []
  before_action :refuse_early, only: :create, if: -> { params[:early] }
  require_second_factor "approve", only: :create, words: -> { "approve #{params[:id]}" }, button: "Approve", back: "/approval-probe", carry: [ :plan_hash, :id, nested: [ :name, list: [] ] ]
  require_second_factor "change_integration", only: :always, words: "change a thing", button: "Save", back: "/approval-probe",
                        secrets: [ { name: "thing[secret]", label: "Password", area: false }, { name: "thing[key]", label: "Key", area: true } ]

  def form = head(:ok)

  def create
    done << [ :create, params[:plan_hash] ]
    return render(plain: "approved") if params[:page]

    redirect_to "/approval-probe?done=1#here", notice: "Approved."
  end

  def always
    done << [ :always, params.dig(:thing, :secret) ]
    render plain: "always"
  end

  private

  def refuse_early = redirect_to("/approval-probe", alert: "Nothing was done.")
end

RSpec.describe "Actions that need a second factor (require_second_factor)", type: :request do
  before(:all) do
    Rails.application.reload_routes_unless_loaded # routes load lazily; append to them, not before them
    routes = Rails.application.routes
    routes.disable_clear_and_finalize = true
    routes.draw do
      get "approval-probe", to: "approval_probe#form"
      post "approval-probe", to: "approval_probe#create"
      patch "approval-probe/always", to: "approval_probe#always"
    end
  ensure
    routes.disable_clear_and_finalize = false
  end

  after(:all) { Rails.application.reload_routes! }

  let(:operator) { Operator.find_by!(email: "operator@example.com") }
  let(:secret) { @enrolment.first }
  let(:recovery_codes) { @enrolment.last }
  let(:script) { { "X-Second-Factor" => "ask" } }

  def page = Nokogiri::HTML(response.body)

  def done = ApprovalProbeController.done

  def approve(headers: {}, **params) = post("/approval-probe", params: { id: "7", plan_hash: "abc", **params }, headers:)

  def always(headers: {}, **params) = patch("/approval-probe/always", params:, headers:)

  def in_another_browser
    other = open_session
    OmniAuth.config.mock_auth[:google_oauth2] = google_auth
    other.post "/auth/google_oauth2"
    other.follow_redirect!
    yield other
  end

  before do
    ApprovalProbeController.done = []
    sign_in_operator
    @enrolment = enrol_second_factor(operator)
  end

  describe "without the dialog's script" do
    it "refuses an action with no code: nothing is done, 403, and a page that asks for one, posting to the same action" do
      approve(nested: { name: "a", list: %w[x y], other: "left out" }, extra: "left out")
      expect(response).to have_http_status(:forbidden)
      expect(done).to be_empty
      expect(response.headers["Cache-Control"]).to eq("no-store")
      expect(page.at_css('meta[name="turbo-cache-control"]')["content"]).to eq("no-cache")
      expect(page.at_css("h1").text).to eq("Enter your code to approve 7")
      form = page.at_css("main form")
      expect([ form["action"], form["method"], form.at_css("button").text ]).to eq([ "/approval-probe", "post", "Approve" ])
      expect(form.at_css("input[name=second_factor_code][autocomplete=one-time-code][required]")["aria-invalid"]).to be_nil
      expect(form.css("[role=alert]")).to be_empty # nothing was wrong: no code was asked for before
      expect(form.css("input[type=hidden]").map { [ _1["name"], _1["value"] ] }).to eq([ [ "plan_hash", "abc" ], [ "id", "7" ], [ "nested[name]", "a" ], [ "nested[list][]", "x" ], [ "nested[list][]", "y" ] ])
      expect(form.at_css("a")["href"]).to eq("/approval-probe")
    end

    it "says what was wrong with a code, never shows it, and does the action once one is right" do
      approve(second_factor_code: "000000")
      expect(response).to have_http_status(:forbidden)
      expect(page.at_css("main [role=alert]").text).to include("That code didn't match. 4 tries left.")
      expect(page.at_css("#second_factor_code").to_h).to include("aria-invalid" => "true", "aria-describedby" => "second_factor_problem")
      expect(response.body).not_to include("000000")

      code = totp_code(secret)
      approve(second_factor_code: code)
      expect(response).to redirect_to("/approval-probe?done=1#here")
      expect(done).to eq([ [ :create, "abc" ] ])

      always(second_factor_code: code)
      expect(response).to have_http_status(:forbidden)
      expect(page.text).to include("That code was already used. Wait for the next one.")
    end

    it "locks after 5 wrong codes with 429 and no box, even for a right code and inside the 8 hours" do
      approve(second_factor_code: totp_code(secret))
      5.times { always(second_factor_code: "000000") }
      expect(response).to have_http_status(:too_many_requests)
      expect(page.at_css("main [role=alert]").text).to include("Too many wrong codes. Try again at")
      expect(page.at_css("#second_factor_code")).to be_nil
      approve(second_factor_code: totp_code(secret, offset: 1))
      expect(response).to have_http_status(:too_many_requests)
      expect(done.size).to eq(1)
    end

    it "refuses an operator with no authenticator, and links to setting one up" do
      SecondFactors.reset!(operator.email)
      approve(second_factor_code: "123456")
      expect(response).to have_http_status(:forbidden)
      expect(page.at_css("main").text.squish).to include("Nothing was done. You need an authenticator app to approve 7.")
      expect(page.at_css("main a.btn")["href"]).to eq(account_path)
      expect(done).to be_empty
    end

    it "never sends a secret back: one that was typed must be typed again, and a blank one is refused before the code is spent" do
      code = totp_code(secret)
      always(thing: { secret: "a typed password", key: "" })
      expect(response.body).not_to include("a typed password")
      field = page.at_css("input[name='thing[secret]']")
      expect(field.to_h).to include("type" => "password", "required" => "required")
      expect(field["value"]).to be_nil
      expect(page.text).to include("Type the credential again")
      expect(page.at_css("textarea[name='thing[key]']")).to be_nil # none was typed, so the saved one is kept, as meant
      retyped = page.css("input[name='second_factor_retyped[]']").map { _1["value"] }
      expect(retyped).to eq([ "thing[secret]" ])

      always(second_factor_retyped: retyped, thing: { secret: "" }, second_factor_code: code)
      expect(response).to have_http_status(:forbidden)
      expect(page.at_css("input[name='thing[secret]'][required]")).to be_present
      expect(done).to be_empty
      always(second_factor_retyped: retyped, thing: "not a form", second_factor_code: code)
      expect(done).to be_empty

      always(second_factor_retyped: retyped, thing: { secret: "typed again" }, second_factor_code: code)
      expect(done).to eq([ [ :always, "typed again" ] ])

      always(thing: { key: "-----BEGIN" })
      expect(page.at_css("textarea[name='thing[key]'][required]").text.strip).to be_empty
    end
  end

  describe "the 8 hours" do
    it "do an action without a code after an accepted one, aren't extended by use, and are this session's only" do
      approve(second_factor_code: totp_code(secret))
      started = Time.current
      [ 1.hour, 90.minutes, 90.minutes, 90.minutes, 90.minutes ].each do |later| # in use, so never 2 hours idle
        travel later
        approve
      end
      expect(done.size).to eq(6)
      in_another_browser do |other|
        other.post "/approval-probe"
        expect(other.response).to have_http_status(:forbidden)
      end

      travel_to(started + 8.hours - 1.second)
      approve
      expect(done.size).to eq(7)
      travel_to(started + 8.hours + 1.second)
      approve
      expect(response).to have_http_status(:forbidden)
      expect(done.size).to eq(7)
    end

    it "always ask for what needs a new code, which then counts for the rest" do
      approve(second_factor_code: totp_code(secret))
      always
      expect(response).to have_http_status(:forbidden)
      travel 30.seconds
      always(second_factor_code: totp_code(secret))
      expect(done.map(&:first)).to eq(%i[create always])
      expect(OperatorSession.sole.second_factor_valid_until).to be_within(1.second).of(8.hours.from_now)
    end

    it "end with the session" do
      approve(second_factor_code: totp_code(secret))
      delete sign_out_path
      sign_in_operator
      approve
      expect(response).to have_http_status(:forbidden)
    end

    it "leave an audit entry for each action done on an earlier code, saying when that was" do
      travel_to Time.utc(2026, 12, 22, 9, 12)
      sign_in_operator
      approve(second_factor_code: totp_code(secret))
      travel 1.hour
      approve
      event = AuditEvent.find_by!(action: "second_factor.relied_on")
      expect(event).to have_attributes(actor_label: operator.email, changeset: { "purpose" => "approve", "accepted_at" => "2026-12-22T09:12:00Z" })
      always
      expect(AuditEvent.where(action: "second_factor.relied_on").count).to eq(1)
      get audit_log_path
      expect(page.at_css("tbody tr").text.squish).to include("Earlier code relied on", "for approving a run · code accepted 09:12 UTC")
    end
  end

  it "says how many recovery codes are left on the next page, once" do
    approve(second_factor_code: recovery_codes.first)
    expect(flash[:notice]).to eq("Approved.")
    get root_path
    expect(page.css("main [role=status]").map { _1.text.squish }.first(2)).to eq([ "Recovery code used. You have 9 left.", "Approved." ])
    get root_path
    expect(page.text).not_to include("Recovery code used")
  end

  describe "for the dialog's script" do
    def answer = response.parsed_body

    it "asks for a code as JSON, naming the action from the server's side, and does nothing until one is right" do
      approve(headers: script)
      expect(response).to have_http_status(:forbidden)
      expect(response.headers.to_h).to include("x-second-factor" => "answer", "cache-control" => "no-store")
      expect(answer).to eq("status" => "code_required", "words" => "approve 7", "problem" => nil)
      expect(AuditEvent.where("action LIKE 'second_factor.step_up%'")).to be_empty # no code isn't a wrong one

      approve(headers: script, second_factor_code: "000000")
      expect(answer).to eq("status" => "wrong", "words" => "approve 7", "problem" => "That code didn't match. 4 tries left.")
      expect(done).to be_empty

      approve(headers: script, second_factor_code: totp_code(secret))
      expect(done.size).to eq(1)
      expect(response).to have_http_status(:ok)
      expect(answer).to eq("location" => "http://www.example.com/approval-probe?done=1#here")
      expect(response.headers["Location"]).to be_nil
      get root_path
      expect(page.at_css("main [role=status]").text).to include("Approved.") # its notice waited for the page
    end

    it "gives a refusal that comes before the code as it is, without asking for one" do
      approve(headers: script, early: "1")
      expect(answer).to eq("location" => "http://www.example.com/approval-probe")
      expect(flash[:alert]).to eq("Nothing was done.")
    end

    it "gives a page as a page" do
      approve(headers: script, page: "1", second_factor_code: totp_code(secret))
      expect(response.body).to eq("approved")
      expect(response.headers["X-Second-Factor"]).to eq("answer")
    end

    it "says when codes are locked, and when there is no authenticator" do
      5.times { approve(headers: script, second_factor_code: "000000") }
      expect(response).to have_http_status(:too_many_requests)
      expect(answer).to match("status" => "locked", "words" => "approve 7", "problem" => /\AToo many wrong codes\. Try again at .+ UTC\.\z/)
      SecondFactors.reset!(operator.email)
      approve(headers: script)
      expect(answer["status"]).to eq("not_enrolled")
    end

    it "says the session ended when it did by time, as nothing but that" do
      approve(second_factor_code: totp_code(secret))
      travel 121.minutes
      approve(headers: script)
      expect(response).to have_http_status(:unauthorized)
      expect(answer).to eq("ended" => true)
      expect(response.headers.to_h).to include("x-second-factor" => "answer", "cache-control" => "no-store")
      expect(done.size).to eq(1)
      get root_path
      expect(response).to redirect_to(sign_in_path)
    end

    context "with the CSRF check on" do
      before { ActionController::Base.allow_forgery_protection = true } # once signed in
      after { ActionController::Base.allow_forgery_protection = false }

      # Signed out in another tab, or in again there: the cookie is new, so the page's own token no longer fits it.
      it "says the same when the page's token isn't this session's, and answers a plain post as before" do
        approve(headers: script, authenticity_token: "from the session before", second_factor_code: totp_code(secret))
        expect(response).to have_http_status(:unauthorized)
        expect(answer).to eq("ended" => true)
        approve(authenticity_token: "from the session before", second_factor_code: totp_code(secret))
        expect(response).to have_http_status(:unprocessable_content)
        expect(done).to be_empty
        expect(AuditEvent.where("action LIKE 'second_factor.step_up%'")).to be_empty # the code wasn't looked at
      end
    end
  end

  # A page left open isn't the operator's activity (owner, 2026-12-22).
  it "doesn't count what a page asks for by itself as activity, but still serves it while the session lives" do
    seen = OperatorSession.sole.last_seen_at
    travel 100.minutes
    get root_path, headers: { "X-Page-Refresh" => "1" }
    expect(response).to have_http_status(:ok)
    expect(OperatorSession.sole.last_seen_at).to eq(seen)
    travel 21.minutes
    get root_path, headers: { "X-Page-Refresh" => "1" }
    expect(response).to redirect_to(sign_in_path)

    sign_in_operator
    travel 100.minutes
    get root_path
    travel 100.minutes
    get root_path
    expect(response).to have_http_status(:ok)
  end

  it "counts a post as activity whatever it says of itself" do
    travel 100.minutes
    approve(headers: { "X-Page-Refresh" => "1" })
    expect(OperatorSession.sole.last_seen_at).to be_within(1.second).of(Time.current)
  end

  it "rejects an unknown purpose when the controller is defined" do
    expect { Class.new(ApplicationController) { require_second_factor "anything", words: "", button: "", back: "" } }.to raise_error(ArgumentError, /unknown second factor purpose/)
  end

  # A view that draws a code box of its own would ask beside the dialog. The boxes left: setting up a new authenticator, and
  # the page without a script (both chosen while designing), and the dialog's own.
  it "leaves no code box in any other view" do
    boxes = Rails.root.glob("app/views/**/*.erb").select { _1.read.match?(/one-time-code|second_factor_code|SecondFactorRequired::PARAM|second_factors\/prompt/) }
    expect(boxes.map { _1.relative_path_from(Rails.root.join("app/views")).to_s }).to contain_exactly("second_factors/_dialog.html.erb", "second_factors/refused.html.erb", "second_factors/setup.html.erb")
  end
end

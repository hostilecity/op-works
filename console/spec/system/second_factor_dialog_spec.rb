require "rails_helper"

# The dialog that asks for an authenticator code (CODE-DIALOG, FR-S.2; mockups code-dialog*.html), in the browser: over a
# page, a form and another dialog, with what was typed kept, the focus, the keyboard and the live pages behind it.
RSpec.describe "The authenticator code dialog", type: :system do
  let(:operator) { Operator.find_by!(email: "operator@example.com") }
  let(:secret) { @enrolment.first }
  let(:change) do
    ChangeRequest.create!(root: "legacy/fleet", title: "Add stg-fleet", state: "waiting_for_approval", plan_hash: "f" * 64, head_sha: "b" * 40, base_sha: "a" * 40, pr_number: 7, branch: "console/change-1",
                          files: [ { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" } } ],
                          **ChangeRequest.requested_by(operator))
  end

  # Each step is a post, then a full page load: more than the usual 2 seconds on a busy machine.
  around { |example| Capybara.using_wait_time(15) { example.run } }

  before do
    sign_in_in_browser
    @enrolment = enrol_second_factor(operator)
  end

  def dialog = find("#second_factor_dialog")

  def focused = page.evaluate_script("document.activeElement.id || document.activeElement.textContent.trim()")

  # The dialog's title once it is open.
  def expect_asked(words) = expect(page).to have_css("#second_factor_dialog[open] h2", text: "Enter your code to #{words}", exact_text: true)

  # What a phone or a password manager does: the whole code at once.
  def fill_code(code)
    page.execute_script("const field = document.querySelector('#second_factor_dialog_code'); field.value = arguments[0]; field.dispatchEvent(new Event('input', { bubbles: true }))", code)
  end

  # Holds the console's answers until released, so what shows meanwhile can be seen.
  def holding_answers
    gate = Queue.new
    allow_any_instance_of(ServiceSecretsController).to receive(:require_second_factor!).and_wrap_original do |original, **asked|
      gate.pop(timeout: 10)
      original.call(**asked)
    end
    yield gate
  end

  it "asks when Approve is pressed, sends itself on the sixth digit, and then doesn't ask for the rest of the session" do
    visit change_request_path(change)
    expect(page).to have_no_field("Authenticator code")
    click_on "Approve"
    expect_asked "approve Create stg-fleet"
    expect(focused).to eq("second_factor_dialog_code")
    expect(change.reload.state).to eq("waiting_for_approval")

    dialog.fill_in "Authenticator code", with: totp_code(secret).insert(3, " ")
    expect(page).to have_text("Approved. The worker merges the pull request and applies the merged commit.")
    expect(change.reload.state).to eq("applying")

    change.update_columns(state: "waiting_for_approval", apply_run_id: nil)
    visit change_request_path(change)
    click_on "Approve"
    expect(page).to have_text("Approved. The worker merges the pull request")
    expect(page).to have_no_css("#second_factor_dialog[open]")
  end

  it "refuses a plan that changed while the dialog was open, and one that changed before it without asking for a code" do
    visit change_request_path(change)
    click_on "Approve"
    expect_asked "approve Create stg-fleet"
    change.update!(plan_hash: "e" * 64)
    fill_code totp_code(secret)
    expect(page).to have_text("Something changed since you opened this page. Check it and approve again.")
    expect(change.reload).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil)

    SecondFactors.ask_again!(OperatorSession.sole)
    change.update!(plan_hash: "d" * 64)
    click_on "Approve"
    expect(page).to have_css("[role=alert]", text: "Something changed since you opened this page.")
    expect(page).to have_no_css("#second_factor_dialog[open]")
  end

  it "keeps everything typed behind a wrong code, a secret included, and takes a recovery code only by its button" do
    visit service_secrets_path
    fill_in "Name", with: "DB_PASSWORD"
    fill_in "Value", with: "a long enough value"
    click_on "Save"
    expect_asked "save the secret DB_PASSWORD"
    fill_code "000000"
    expect(dialog).to have_css("[role=alert]", text: "That code didn't match. 4 tries left.")
    expect(dialog.find_field("Authenticator code").value).to eq("")
    expect(dialog.find_field("Authenticator code")["aria-invalid"]).to eq("true")
    expect(focused).to eq("second_factor_dialog_code")
    expect([ find_field("Name").value, find_field("Value").value ]).to eq([ "DB_PASSWORD", "a long enough value" ])

    fill_code "000000" # the one just refused isn't sent again by itself
    expect(dialog).to have_css("[role=alert]", text: "4 tries left.")
    expect(operator.second_factor.reload.failed_attempts).to eq(1)

    dialog.click_on "Use a recovery code"
    expect(focused).to eq("second_factor_dialog_recovery")
    dialog.fill_in "Recovery code", with: SecondFactors::RecoveryCodes.display(@enrolment.last.first)
    expect(ServiceSecret.count).to eq(0)
    dialog.click_on "Continue"
    expect(page).to have_text("Saved DB_PASSWORD.").and have_text("Recovery code used. You have 9 left.")
    expect(ServiceSecret.sole.value).to eq("a long enough value")
    expect(find_field("Value").value).to eq("")
  end

  it "sends a filled-in code once, a double press once, and closes for nothing until the answer comes" do
    visit service_secrets_path
    fill_in "Name", with: "DB_PASSWORD"
    fill_in "Value", with: "a long enough value"
    page.execute_script("const save = [...document.querySelectorAll('main button')].find((b) => b.textContent.trim() === 'Save'); save.click(); save.click()")
    expect_asked "save the secret DB_PASSWORD"
    dialog.click_on "Cancel"
    holding_answers do |gate|
      click_on "Save"
      expect(page).to have_css("main button[data-busy][aria-disabled=true]", text: "Save") # and nothing opens until the console says
      expect(page).to have_no_css("#second_factor_dialog[open]")
      gate << :go
      expect_asked "save the secret DB_PASSWORD"
      code = totp_code(secret)
      2.times { fill_code code }
      expect(dialog).to have_text("Checking")
      expect(dialog.all("button", visible: :visible).map(&:disabled?)).to all(be(true))
      expect(dialog.find_field("Authenticator code")[:readOnly]).to be_truthy
      2.times { find("#second_factor_dialog_code").send_keys(:escape) }
      page.execute_script("document.querySelector('#second_factor_dialog').close()") # a phone's Back, twice
      expect(page).to have_css("#second_factor_dialog[open]", text: "Checking")
      gate << :go
    end
    expect(page).to have_text("Saved DB_PASSWORD.")
    expect(AuditEvent.where(action: "service_secret.set").count).to eq(1)
    expect(AuditEvent.where("action LIKE 'second_factor.step_up%'").count).to eq(1)
  end

  it "shows the pressed button busy, then gives the focus back to it when the dialog is closed, however it is" do
    visit change_request_path(change)
    [ -> { dialog.click_on "Cancel" }, -> { dialog.find("button[aria-label=Close]").click }, -> { find("#second_factor_dialog_code").send_keys(:escape) },
      -> { page.driver.browser.mouse.click(x: 5, y: 5) } ].each do |close|
      click_on "Approve"
      expect_asked "approve Create stg-fleet"
      close.call
      expect(page).to have_no_css("#second_factor_dialog[open]")
      expect(focused).to eq("Approve")
      expect(page).to have_no_css("[data-busy], [aria-disabled]")
    end
    expect(change.reload.state).to eq("waiting_for_approval")
  end

  it "opens over another dialog, and Escape closes only itself" do
    ServiceSecret.put!(name: "DB_PASSWORD", value: "a long enough value", actor: operator)
    visit service_secrets_path
    find("#remove_secret_DB_PASSWORD").click
    expect(page).to have_css("#remove_secret_dialog", text: "Remove DB_PASSWORD?")
    within("#remove_secret_dialog") { click_on "Remove" }
    expect_asked "remove the secret DB_PASSWORD"
    find("#second_factor_dialog_code").send_keys(:escape)
    expect(page).to have_no_css("#second_factor_dialog[open]")
    expect(page).to have_css("#remove_secret_dialog[open]")
    expect(focused).to eq("Remove")

    within("#remove_secret_dialog") { click_on "Remove" }
    fill_code totp_code(secret)
    expect(page).to have_text("Removed DB_PASSWORD.")
    expect(page).to have_no_css("#remove_secret_dialog")
    expect(ServiceSecret.count).to eq(0)
  end

  it "says when codes are locked, when there is no authenticator, and goes on once one is set up in another tab" do
    visit change_request_path(change)
    operator.second_factor.update!(locked_until: 10.minutes.from_now)
    click_on "Approve"
    expect(dialog).to have_css("h2", text: "Codes are locked").and have_css("[role=alert]", text: "Too many wrong codes. Try again at")
    expect(dialog).to have_no_field("Authenticator code")
    dialog.find(".btn-outline", text: "Close").click

    SecondFactors.reset!(operator.email)
    click_on "Approve"
    expect(dialog).to have_css("h2", text: "Set up an authenticator first").and have_text("You need an authenticator app to approve Create stg-fleet.")
    expect(dialog.find_link("Set one up")[:target]).to eq("_blank")
    dialog.click_on "Cancel"
    enrol_second_factor(operator)
    OperatorSession.sole.update!(second_factor_valid_until: 8.hours.from_now)
    click_on "Approve"
    expect(page).to have_text("Approved.")
  end

  it "says the session ended, by time or by signing out in another tab, with what was typed still there" do
    ActionController::Base.allow_forgery_protection = true
    visit service_secrets_path
    fill_in "Name", with: "DB_PASSWORD"
    fill_in "Value", with: "a long enough value"
    OperatorSession.sole.update!(last_seen_at: 3.hours.ago)
    click_on "Save"
    expect(dialog).to have_css("h2", text: "Your session ended").and have_text("Nothing was done. Reload and sign in again.")
    dialog.find(".btn-outline", text: "Close").click
    expect(find_field("Value").value).to eq("a long enough value")

    click_on "Save" # the cookie is a new one now, so the page's token no longer fits it: as after a sign-out elsewhere
    expect(dialog).to have_css("h2", text: "Your session ended")
    expect(find_field("Value").value).to eq("a long enough value")
    dialog.click_on "Reload"
    expect(page).to have_button("Sign in with Google")
    expect(ServiceSecret.count).to eq(0)
  ensure
    ActionController::Base.allow_forgery_protection = false
  end

  it "says that the console didn't answer, and never sends it again by itself" do
    visit change_request_path(change)
    page.execute_script("window.fetches = 0; window.fetch = () => { window.fetches += 1; return Promise.reject(new TypeError('offline')) }")
    click_on "Approve"
    expect(dialog).to have_css("h2", text: "No answer").and have_text("This may have gone through: check before you try again.")
    expect(page.evaluate_script("window.fetches")).to eq(1)
    dialog.click_on "Check"
    expect(page).to have_no_css("#second_factor_dialog[open]")
    expect(page).to have_css("h1", text: "Create stg-fleet")
  end

  it "stops waiting for a console that never answers, without a code and with one" do
    visit change_request_path(change)
    page.execute_script("AbortSignal.timeout = ((within) => (ms) => { window.waited = ms; return within(300) })(AbortSignal.timeout.bind(AbortSignal))")
    page.execute_script("window.console_fetch = window.fetch; window.stall = (url, { signal }) => new Promise((_, stop) => signal.addEventListener('abort', () => stop(signal.reason))); window.fetch = window.stall")
    click_on "Approve"
    expect(dialog).to have_css("h2", text: "No answer")
    expect(page.evaluate_script("window.waited")).to eq(45_000)
    dialog.find(".btn-outline", text: "Close").click
    expect(page).to have_no_css("[data-busy]")

    page.execute_script("window.fetch = (url, sent) => sent.body.get('second_factor_code') ? window.stall(url, sent) : window.console_fetch(url, { ...sent, signal: undefined })")
    click_on "Approve"
    expect_asked "approve Create stg-fleet"
    fill_code totp_code(secret)
    expect(dialog).to have_css("h2", text: "No answer") # not Checking for ever
    dialog.find(".btn-outline", text: "Close").click
    expect(page).to have_no_css("#second_factor_dialog[open]")
  end

  it "draws a refused form in place, and leaves no text area secret in the page, Back or Turbo's cache after a save" do
    visit edit_integration_path("github_app")
    fill_in "App ID", with: "12x"
    fill_in "Infrastructure repository", with: "example-org/infra"
    fill_in "Private key", with: GithubAppSupport.pem
    click_on "Save and test"
    expect_asked "change GitHub"
    expect(find_field("Private key").value).to include("PRIVATE KEY") # the form behind is as it was
    fill_code totp_code(secret)
    expect(page).to have_css("#integration_settings_app_id_error", text: "App ID must")
    expect(focused).to eq("integration_settings_app_id")
    expect(page).to have_css("#second_factor_dialog", visible: :hidden, count: 1)
    expect(find_field("App ID").value).to eq("12x")
    expect(find_field("Private key").value).to eq("") # never sent back

    fill_in "App ID", with: "1048213"
    fill_in "Private key", with: GithubAppSupport.pem
    click_on "Save and test"
    expect_asked "change GitHub"
    fill_code totp_code(secret, offset: 1)
    expect(page).to have_text("Saved GitHub. Testing it now.")
    expect(find_field("Private key").value).to eq("")
    fill_in "Private key", with: "typed, then left"
    find(".back").click
    expect(page).to have_css("h1", text: "Settings")
    page.go_back
    expect(page).to have_field("Private key", with: "")
    page.go_back
    expect(page).to have_no_text("typed, then left")
  end

  it "shows new recovery codes once: Back never brings them again" do
    visit new_recovery_codes_path
    click_on "Make new codes"
    expect_asked "make new recovery codes"
    fill_code totp_code(secret)
    expect(page).to have_css("#recovery_codes li", count: 10)
    codes = all("#recovery_codes li").map(&:text)
    click_on "I've saved them"
    expect(page).to have_css("h1", text: "Your account")
    expect(page).to have_text("No code needed until")
    page.go_back
    expect(page).to have_button("Make new codes")
    expect(page).to have_no_text(codes.first)
  end

  it "loads the page again when the answer's address differs only after its #" do
    visit service_secrets_path
    allow_any_instance_of(ServiceSecretsController).to receive(:service_secrets_path).and_return("/settings/service-secrets#added")
    page.execute_script("window.seen = true")
    fill_in "Name", with: "DB_PASSWORD"
    fill_in "Value", with: "a long enough value"
    click_on "Save"
    fill_code totp_code(secret) if page.has_css?("#second_factor_dialog[open]")
    expect(page).to have_text("Saved DB_PASSWORD.")
    expect(page.evaluate_script("window.seen")).to be_nil
  end

  describe "a live page" do
    let!(:image) do
      Image.create!(family: "debian13", version: "debian13-2026-w47", state: "built", built_at: 1.day.ago, gates: Runs::ImageBuildJob::GATES.keys.index_with { "ok" }, commit_sha: "a" * 40, iso_sha256: "b" * 64,
                    ova_sha256: "c" * 64, ova_path: "/rails/storage/images/debian13-2026-w47/debian13-2026-w47.ova",
                    build_run: Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "succeeded", **Run.starter_columns(operator)))
    end

    def refresh = page.execute_script("document.body.insertAdjacentHTML('beforeend', '<turbo-stream action=\"refresh\"></turbo-stream>')")

    it "waits with its refresh while the dialog is open, then makes it" do
      visit "/images/#{image.id}"
      page.execute_script("document.querySelector('main').dataset.seen = '1'")
      click_on "Approve and promote"
      expect_asked "promote debian13-2026-w47"
      refresh
      sleep 0.5
      expect(page).to have_css("#second_factor_dialog[open]").and have_css("main[data-seen]")
      expect(focused).to eq("second_factor_dialog_code")
      dialog.click_on "Cancel"
      expect(page).to have_no_css("main[data-seen]")
      expect(page).to have_button("Approve and promote")
    end

    # What a page's requests say of the operator, long after the last key or press.
    it "counts a click without a press, as assistive technology sends, and a form whose question was open a while" do
      visit "/images/#{image.id}"
      page.execute_script("window.sent = []; document.addEventListener('turbo:before-fetch-request', ({ detail }) => window.sent.push([detail.fetchOptions.method.toUpperCase(), detail.fetchOptions.headers['X-Page-Refresh'] || null]))")
      page.execute_script("window.ahead = 0; performance.now = ((now) => () => now() + window.ahead)(performance.now.bind(performance)); window.ahead += 6000")
      refresh
      sleep 0.1 until page.evaluate_script("window.sent.length") == 1
      expect(page.evaluate_script("window.sent[0]")).to eq([ "GET", "1" ])

      page.execute_script("window.ahead += 6000; document.querySelector('nav a[href=\"/disks\"]').click()") # no pointerdown
      expect(page).to have_css("h1", text: "Disks")
      expect(page.evaluate_script("window.sent.at(-1)")).to eq([ "GET", nil ])

      visit change_request_path(change)
      page.execute_script("window.sent = []; document.addEventListener('turbo:before-fetch-request', ({ detail }) => window.sent.push([detail.fetchOptions.method.toUpperCase(), detail.fetchOptions.headers['X-Page-Refresh'] || null]))")
      page.execute_script("window.confirm = () => { performance.now = ((now) => () => now() + 60000)(performance.now.bind(performance)); return true }") # open for a minute
      click_on "Reject"
      expect(page).to have_css("#change_status", text: "Rejected")
      expect(page.evaluate_script("window.sent.find(([method]) => method === 'POST')")).to eq([ "POST", nil ])
    end

    # Its refreshes aren't the operator's activity (owner, 2026-12-22); a click is.
    it "goes idle when it is left open" do
      visit "/images/#{image.id}"
      OperatorSession.sole.update!(last_seen_at: 100.minutes.ago)
      page.execute_script("performance.now = ((now) => () => now() + 6000)(performance.now.bind(performance)); document.querySelector('main').dataset.seen = '1'")
      refresh
      expect(page).to have_no_css("main[data-seen]")
      expect(OperatorSession.sole.last_seen_at).to be < 99.minutes.ago
      page.driver.browser.mouse.move(x: 5, y: 5)
      find("nav a", text: "Disks").hover # Turbo fetches it already, and the click makes no request of its own
      sleep 0.5
      find("nav a", text: "Disks").click
      expect(page).to have_css("h1", text: "Disks")
      expect(OperatorSession.sole.last_seen_at).to be > 1.minute.ago
    end
  end
end

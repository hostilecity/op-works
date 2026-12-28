require "rails_helper"

# Maintenance in the browser (INSTANCE-MAINTENANCE; mockups instance-maintenance*.html): from the header, one dialog, closed
# with the keyboard, a code, and a line that follows what the tunnel shows without a reload.
RSpec.describe "Maintenance", type: :system do
  include_context "a tunnel with maintenance"

  let(:totp_secret) { enrol_second_factor(Operator.find_by!(email: "operator@example.com")).first }

  before do
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: Audit::SYSTEM) }
    routes!(tunnel, "app.example.net" => "web-1")
    sign_in_in_browser
  end

  it "opens, closes with Escape, and is turned on with a code" do
    visit instance_path(web, tab: "settings")
    click_on "Maintenance"
    expect(page).to have_css("#maintenance_dialog h2", text: "Turn on maintenance for web-1?")
    page.driver.browser.keyboard.type(:Escape)
    expect(page).to have_no_css("#maintenance_dialog")
    expect(page).to have_current_path(instance_path(web, tab: "settings"))

    click_on "Maintenance"
    code = totp_code(totp_secret)
    within("#maintenance_dialog") { click_on "Turn on" }
    expect(page).to have_text("Enter your code to turn on maintenance for web-1")
    page.driver.browser.keyboard.type(code)
    expect(page).to have_css("#maintenance_line", text: "Waiting to turn on maintenance")
    expect(page).to have_no_css("#maintenance_open")
    expect(switches.sole.parameters).to include("app" => "web-1", "instance" => "tunnel-1", "turn" => "on")
  end

  # MAINTENANCE-JSON; mockups maintenance-json*.html.
  it "sends JSON as it was typed, whose fields show only while it is chosen" do
    visit instance_path(web, dialog: "maintenance", turn: "on")
    expect(page).to have_checked_field("maintenance_answer_page")
    expect(page).to have_no_field("HTTP code")
    choose "maintenance_answer_json"
    fill_in "HTTP code", with: "302"
    fill_in "maintenance_json", with: %({\n  "error": "maintenance"\n  "retry": true\n})
    code = totp_code(totp_secret)
    within("#maintenance_dialog") { click_on "Turn on" }
    expect(page).to have_css("#maintenance_code_error", text: "Use 200, or a code from 400 to 599")
    expect(page).to have_css("#maintenance_json_error", text: "This isn't valid JSON: see line 3")
    expect(switches).to be_empty
    expect(accessibility_problems).to eq([])
    fill_in "HTTP code", with: "429"
    typed = %({\n  "error": "maintenance",\n  "retry": true\n})
    fill_in "maintenance_json", with: typed
    within("#maintenance_dialog") { click_on "Turn on" }
    expect(page).to have_text("Enter your code to turn on maintenance for web-1")
    page.driver.browser.keyboard.type(code)
    expect(page).to have_css("#maintenance_line", text: "Waiting to turn on maintenance")
    expect(switches.sole.maintenance["answer"]).to eq("code" => 429, "body" => typed)

    switches.destroy_all
    answer = MaintenanceAnswer.load("code" => 429, "body" => typed)
    copy = Maintenance.sole
    copy.update!(tunnels: [ tunnel.id ], answer: answer.to_h, changed_by_label: "jane@example.com", changed_at: 1.minute.ago)
    found!(tunnel, [ "web-1" ], answers: { "web-1" => answer.digest })
    visit instance_path(web)
    click_on "See the JSON"
    expect(page).to have_css("#maintenance_json_dialog pre", text: typed, exact_text: true, normalize_ws: false)
    expect(accessibility_problems).to eq([])
    within("#maintenance_json_dialog") { find("a.btn-outline").click }
    expect(page).to have_no_css("#maintenance_json_dialog")
    click_on "Change"
    expect(page).to have_field("maintenance_json", with: typed)
  end
end

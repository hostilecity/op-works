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
    expect(page).to have_css("#maintenance_line", text: "Turning on maintenance…")
    expect(page).to have_no_css("#maintenance_open")
    expect(switches.sole.parameters).to include("app" => "web-1", "instance" => "tunnel-1", "turn" => "on")
  end
end

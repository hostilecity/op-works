require "rails_helper"

# Reboot in the browser (INSTANCE-REBOOT; mockups instance-reboot*.html): from the header and from the row menu, one
# dialog, closed with the keyboard, and a press that starts one run whose line shows on the page.
RSpec.describe "Reboot", type: :system do
  let!(:instance) do
    Instance.create!(tenant: "legacy/fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on",
                     disk_count: 1, observed_at: Time.current)
  end

  before do
    Integration.transaction { Integration.for("vsphere").change!(settings: { server: "esxi.lan", user: "svc-console" }, secret: "vsphere-#{'p' * 20}", actor: Audit::SYSTEM) }
    sign_in_in_browser
  end

  let(:totp_secret) { enrol_second_factor(Operator.find_by!(email: "operator@example.com")).first }

  it "opens from the row menu, closes with Escape, and reboots from the header" do
    visit instances_path
    find("summary[aria-label='Actions for web-1']").click
    click_on "Reboot"
    expect(page).to have_css("#reboot_dialog h2", text: "Reboot web-1?")
    page.driver.browser.keyboard.type(:Escape)
    expect(page).to have_no_css("#reboot_dialog")
    expect(page).to have_current_path(instance_path(instance, tab: "overview"))

    click_on "Reboot"
    code = totp_code(totp_secret)
    within("#reboot_dialog") { click_on "Reboot" }
    expect(page).to have_text("Enter your code to reboot web-1")
    page.driver.browser.keyboard.type(code)
    expect(page).to have_css("#reboot_line", text: "Waiting to reboot")
    expect(page).to have_no_css("#reboot_open")
    expect(Run.where(job_type: "reboot").count).to eq(1)
  end
end

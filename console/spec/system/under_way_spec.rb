require "rails_helper"

# Work under way in the browser (UX-UNDER-WAY): the clock counts on in the words the server said it in, and a press leaves
# its button off.
RSpec.describe "Work under way", type: :system do
  include_context "maintenance records"

  it "counts on by itself, and says that a press works where it was made" do
    new_tenant!("shop", root_written: true, interface_identifier: "opt8")
    web = instance!("web-1", tenant: "shop")
    Heartbeat.beat!("worker")
    sign_in_in_browser
    since = 57.seconds.ago
    Run.create!(job_type: "reboot", root: "shop", state: "running", parameters: { "tenant" => "shop", "instance" => "web-1" }, created_at: since, started_at: since, heartbeat_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
    visit instance_path(web)
    expect(page).to have_css("#reboot_line", text: /Rebooting, 5\d s/)
    expect(page).to have_css("#reboot_line", text: "Rebooting, 1 min", wait: 8)

    visit instances_path
    click_on "Refresh"
    expect(page).to have_button("Reading…", disabled: true)
    expect(page).to have_no_css("[role=status]", text: "Planning")
    expect(accessibility_problems).to eq([])
  end
end

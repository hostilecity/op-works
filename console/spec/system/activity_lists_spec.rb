require "rails_helper"

# Activity in the browser (NEW-LOOK; mockup activity-v3.html): its three lists at every width, and its filters.
RSpec.describe "Activity", type: :system do
  before do
    new_tenant!("a-long-name-of-24-letters"[0, 24], root_written: true, interface_identifier: "opt1")
    [ "Let a-long-name-of-24-letter reach payments-and-invoices on 443 and 8443", "Resize database-1" ].each_with_index do |title, i|
      ChangeRequest.new(root: "network", kind: "access", title:, state: "proposing", files: [], target_path: "x#{i}", **ChangeRequest.requested_by(create(:operator, email: "someone-with-a-long-name-#{i}@example.com"))).save!(validate: false)
    end
    run = Run.create!(job_type: "restore_test", state: "failed", failure_reason: "error", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "instance" => "a-database-with-a-long-name-1" }, started_at: 1.hour.ago, finished_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
    RunLog.new(run).console("Failed: there is not enough free disk on a-database-with-a-long-name-1 for a copy of its largest database")
    sign_in_in_browser
  end

  it "fits at every width, on each tab" do
    [ activity_path, other_activity_path, audit_log_path ].each do |path|
      visit path
      expect(page).to have_css(".tn")
      expect_to_fit
    end
  end

  it "filters as a select changes, and the segments keep it" do
    visit other_activity_path
    select "Restore test", from: "Type"
    expect(page).to have_current_path("/activity/other?type=restore_test")
    click_on "Didn't finish"
    expect(page).to have_current_path("/activity/other?state=failed&type=restore_test").and have_css(".tn", count: 1)
    click_on "Clear"
    expect(page).to have_current_path("/activity/other")
  end
end

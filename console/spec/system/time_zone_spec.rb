require "rails_helper"

# The browser gives its time zone the first time (LOCAL-TIME), and a schedule's line follows what is typed.
RSpec.describe "Time zone", type: :system do
  let(:db) { Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, power_state: "on", observed_at: Time.current) }

  before do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant: db.tenant, name: db.name, state: "generated", commit_sha: "a" * 40, synced_at: Time.current,
                            services: { "docker" => {}, "postgres" => { "app_user" => "shop", "app_databases" => %w[shop], "app_password" => { "secret" => "SHOP" } },
                                        "backup_agent" => { "method" => "pg_dump", "databases" => %w[shop], "interval" => "daily", "at" => "02:00" } })
    page.driver.browser.page.command("Emulation.setTimezoneOverride", timezoneId: "America/New_York")
  end

  after { page.driver.browser.page.command("Emulation.setTimezoneOverride", timezoneId: "") }

  it "is known from the sign-in on" do
    sign_in_in_browser
    expect(Operator.sole.time_zone).to eq("America/New_York")
    visit account_path
    find_by_id("time_zone_open").click
    expect(page).to have_select("Show times in", selected: "New York")
    select "Tokyo", from: "Show times in"
    click_on "Save"
    expect(page).to have_text("Times are now shown in Tokyo.")
  end

  it "says that a schedule stays at the time typed, in a zone whose clocks change" do
    sign_in_in_browser
    visit instance_path(db, tab: "postgres", dialog: "backup_settings")
    expect(page).to have_no_text("when the clocks change")
    select "New York", from: "backup_policy_zone"
    expect(page).to have_text("Stays at 02:00 when the clocks change")
    fill_in "At", with: "03:30"
    expect(page).to have_text("Stays at 03:30 when the clocks change")
    fill_in "At", with: "3"
    expect(page).to have_no_text("when the clocks change")
  end
end

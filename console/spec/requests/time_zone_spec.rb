require "rails_helper"

# Each person's time zone (LOCAL-TIME, FR-S.6; owner, 2026-12-26; mockups local-time-account.html and local-time-dialog.html).
RSpec.describe "Your time zone", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def asks? = page.at_css("meta[name=time-zone]").present?

  def shown = page.at_css("section[aria-labelledby=time_zone_heading] small").text

  it "is taken from the browser once, and UTC until then" do
    get account_path
    expect([ asks?, shown ]).to eq([ true, "UTC" ])
    cookies[:time_zone] = "America/New_York"
    get account_path
    expect([ asks?, shown, operator.reload.time_zone ]).to eq([ false, "New York", "America/New_York" ])
    cookies[:time_zone] = "Asia/Tokyo"
    get account_path
    expect([ shown, operator.reload.time_zone ]).to eq([ "New York", "America/New_York" ])
  end

  it "takes a browser's older name for a zone, and nothing that isn't one" do
    cookies[:time_zone] = "Mars/Olympus"
    get account_path
    expect([ response.status, asks?, operator.reload.time_zone ]).to eq([ 200, true, nil ])
    cookies[:time_zone] = "Asia/Calcutta"
    get account_path
    expect([ shown, operator.reload.time_zone ]).to eq([ "Kolkata", "Asia/Kolkata" ])
  end

  it "is changed on Your account, to one of the list" do
    get account_path(dialog: "time_zone")
    choices = page.css("#time_zone option")
    expect(choices.first(2).map(&:text)).to eq([ "UTC", "Abidjan" ])
    expect(choices.select { _1["selected"] }.map(&:text)).to eq([ "UTC" ])
    patch time_zone_path, params: { time_zone: "Europe/London" }
    expect(response).to redirect_to(account_path)
    follow_redirect!
    expect(shown).to eq("London")
    expect(page.text).to include("Times are now shown in London.")
    patch time_zone_path, params: { time_zone: "London" }
    expect(response).to redirect_to(account_path(dialog: "time_zone"))
    expect(flash[:alert]).to eq("The time zone wasn't changed: choose one of the list.")
    expect(operator.reload.time_zone).to eq("Europe/London")
  end

  it "knows every older name by one of the list" do
    expect(TimeZones::RENAMED.values - TimeZones.names).to be_empty
    expect(TimeZones.names.map { TimeZones.label(_1) }.tally.values).to all(eq(1))
    expect(TimeZones.names).to all(satisfy { TimeZones[_1] })
  end

  describe "a backup's schedule" do
    let(:instance) { Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, power_state: "on", observed_at: Time.current) }
    let(:policy) { { "method" => "pgbackrest", "databases" => %w[shop], "at" => "02:00" } }

    before do
      travel_to(Time.utc(2026, 12, 26, 15))
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
      operator.update!(time_zone: "America/New_York")
    end

    def backups(inputs, dialog: nil)
      InstanceService.where(name: "db-1").delete_all
      InstanceService.create!(tenant: instance.tenant, name: "db-1", state: "generated", commit_sha: "a" * 40, synced_at: Time.current,
                              services: { "docker" => {}, "postgres" => { "app_user" => "shop", "app_databases" => %w[shop], "app_password" => { "secret" => "SHOP" } }, "backup_agent" => inputs })
      get instance_path(instance, tab: "postgres", dialog:)
    end

    def card = page.at_css("section#backups").text.squish

    def field = page.at_css("#backup_policy_at").parent

    it "from before zones stays in UTC, says so, and its next run is in the reader's zone" do
      backups(policy)
      expect(card).to include("Daily at 02:00 UTC, full on Sundays", "NextToday 21:00 Full")
      backups(policy, dialog: "backup_settings")
      expect(field.css("option").map { [ _1.text, _1["selected"].present? ] }).to eq([ [ "UTC", true ], [ "New York", false ] ])
      expect(field.at_css("#backup_policy_clocks")["hidden"]).to be_present
    end

    it "in the reader's zone is typed and shown in it, and says that it stays at its time" do
      backups(policy.merge("zone" => "America/New_York"))
      expect(card).to include("Daily at 02:00, full on Sundays", "NextTomorrow 02:00 Full")
      backups(policy.merge("zone" => "America/New_York"), dialog: "backup_settings")
      expect(field.text.squish).to eq("At Stays at 02:00 when the clocks change")
      expect(field.at_css("input[type=hidden]").to_h).to include("name" => "backup_policy[zone]", "value" => "America/New_York")
      expect(field.at_css("#backup_policy_at")["aria-describedby"]).to eq("backup_policy_clocks")
    end

    it "is refused in a zone that isn't one, with the form as it was typed" do
      backups(policy)
      typed = { backup_policy: { backup_method: "pgbackrest", databases: "shop", at: "02:00", zone: "/" } }
      post change_backups_instance_path(instance), params: typed
      expect([ response.status, field.css("option").map(&:text) ]).to eq([ 422, [ "/", "New York" ] ])
    end

    it "is asked for in UTC until main's backup role takes a zone" do
      allow(BackupSchedule).to receive(:zoned?).and_return(false)
      backups(policy, dialog: "backup_settings")
      expect(field.text.squish).to eq("At (UTC)")
      expect(field.at_css("input[type=hidden]")["value"]).to eq("UTC")
    end
  end
end

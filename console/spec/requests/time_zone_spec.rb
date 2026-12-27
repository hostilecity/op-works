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

  describe "days" do
    before do
      travel_to(Time.utc(2026, 12, 27, 3)) # 22:00 on the 26th in New York
      operator.update!(time_zone: "America/New_York")
    end

    it "on Activity are the reader's" do
      [ 1.hour, 23.hours ].each { |ago| Run.create!(job_type: "plan", state: "succeeded", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", created_at: ago.ago, finished_at: ago.ago, **Run.starter_columns(operator)) }
      get other_activity_path
      expect(page.css("time").map { [ _1.text, _1["title"] ] }).to include([ "21:00", "27 Dec 02:00 UTC" ], [ "23:00", "26 Dec 04:00 UTC" ])
      expect(page.text).to include("Today", "Yesterday")
      get activity_path
      expect(page.at_css("#other_activity_today").text).to eq("Checks and backups: 1 today")
    end

    it "in the audit log's From and To are the reader's" do
      found = ->(day) { AuditLog.new({ from: day, to: day }, zone: TimeZones["America/New_York"]).scope.to_sql }
      expect(found.("2026-12-26")).to include("2026-12-26 05:00:00", "2026-12-27 05:00:00")
      expect(found.("2027-03-14")).to include("2027-03-14 05:00:00", "2027-03-15 04:00:00") # 23 hours
      get audit_log_path
      expect(page.at_css("label.day input")["title"]).to be_nil
    end
  end

  describe "a restore's time" do
    let(:zone) { TimeZones["America/New_York"] }

    def read(typed, name = "America/New_York") = RestoreTime.read(typed, name)&.then { RestoreTime.exact_text(_1) }

    it "is read in the zone its form showed, or in UTC with UTC after it" do
      expect([ " 2026-12-20 02:00:00 ", "2026-12-20 07:00:00 UTC", "2026-12-20 07:00:00UTC", "2026-12-20T07:00:00Z" ].map { read(_1) }.uniq).to eq([ "2026-12-20T07:00:00Z" ])
      expect(read("2026-12-20 02:00:00", "UTC")).to eq("2026-12-20T02:00:00Z")
      expect([ nil, " " ].map { read(_1, nil) }).to eq([ nil, nil ])
      expect(read("2026-12-20 02:00:00 UTC", nil)).to eq("2026-12-20T02:00:00Z")
    end

    it "is refused without a zone it knows, when it isn't a time, or isn't one moment" do
      [ nil, "", "/", "New York" ].each { |name| expect { read("2026-12-20 02:00:00", name) }.to raise_error(RestoreTime::Refused, /didn't say which time zone/) }
      [ "yesterday", "2026-02-31 00:00:00", "2026-12-20 24:00:00", "2026-12-20 23:59:60", "2026-12-20 02:00" ].each do |typed|
        [ typed, "#{typed} UTC" ].each { |text| expect { read(text) }.to raise_error(RestoreTime::Refused, "the time must be as YYYY-MM-DD HH:MM:SS") }
      end
      expect { read("2026-11-01 01:30:00") }.to raise_error(RestoreTime::Refused, "2026-11-01 01:30:00 came twice in New York, as the clocks changed. Type it in UTC, with UTC after it")
      expect { read("2026-03-08 02:30:00") }.to raise_error(RestoreTime::Refused, /didn't come in New York/)
    end

    it "is what a page carries only as the moment itself, and goes back into the field in its zone" do
      moment = Time.utc(2026, 11, 1, 6, 30)
      expect(RestoreTime.exact("2026-11-01T06:30:00Z")).to eq(moment)
      expect([ nil, "2026-11-01 06:30:00", "2026-11-01T99:30:00Z", "2026-11-01 06:30:00Z" ].map { RestoreTime.exact(_1) }).to eq([ nil, nil, nil, nil ])
      expect([ RestoreTime.field(moment, zone), RestoreTime.field(moment + 6.hours, zone) ]).to eq([ "2026-11-01 06:30:00 UTC", "2026-11-01 07:30:00" ])
    end

    describe "on its way to a run" do
      let(:db) { Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, power_state: "on", observed_at: Time.current) }
      let(:form) { { database: "shop", from: "time", time: "2026-12-26 03:00:00", zone: "America/New_York" } }

      before do
        travel_to(Time.utc(2026, 12, 26, 15))
        operator.update!(time_zone: "America/New_York")
        allow_any_instance_of(Integration).to receive(:set_up?).and_return(true)
        StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
        InstanceService.create!(tenant: db.tenant, name: "db-1", state: "generated", commit_sha: "a" * 40, synced_at: Time.current,
                                services: { "docker" => {}, "postgres" => { "app_databases" => %w[shop] }, "backup_agent" => { "method" => "pgbackrest", "databases" => %w[shop], "at" => "02:00" } })
        BackupCheck.create!(tenant: db.tenant, name: "db-1", kind: "status", state: "ok", summary: "Backups are current.", details: { "oldest_ended" => "2026-01-01T02:40:00Z" }, checked_at: Time.current)
      end

      def restore(**more) = post(restore_instance_path(db), params: { restore: { **form, **more } })

      def started = Run.where(job_type: "restore").order(:id).last&.parameters&.fetch("time", nil)

      def carried = page.at_css("dialog form").css("input[type=hidden]").to_h { [ _1["name"], _1["value"] ] }.except("authenticity_token")

      it "sends the zone it showed, and is read in that one though theirs changed since" do
        get instance_path(db, tab: "postgres", dialog: "restore")
        expect(page.at_css("label[for=restore_time]").text).to eq("Time (New York)")
        expect(page.at_css("input[name='restore[zone]']")["value"]).to eq("America/New_York")
        operator.update!(time_zone: "Asia/Tokyo")
        restore(mode: "new")
        expect(started).to eq("2026-12-26 08:00:00")
        expect(flash[:notice]).to eq("Restoring shop into shop_restored on db-1 as at 26 Dec 2026 03:00:00 New York time (26 Dec 2026 08:00:00 UTC).")
      end

      it "starts nothing without the zone, as from a form open since before it was sent" do
        restore(mode: "new", zone: nil)
        expect(flash[:alert]).to eq("Nothing was restored: the page didn't say which time zone the time is in. Type it again.")
        restore(mode: "new", zone: "Mars/Olympus")
        expect(flash[:alert]).to include("didn't say which time zone")
        expect(started).to be_nil
        restore(mode: "new", zone: nil, time: "2026-12-26 08:00:00 UTC")
        expect(started).to eq("2026-12-26 08:00:00")
      end

      it "is on the run's page as it was confirmed: what came of it, why it failed, and Technical details" do
        restore(mode: "new")
        run = Run.where(job_type: "restore").sole
        said = "26 Dec 2026 03:00:00 New York time (26 Dec 2026 08:00:00 UTC)"
        run.update_columns(state: "succeeded", finished_at: Time.current, summary: "Restored shop into shop_restored on db-1 as at 2026-12-26 08:00:00 UTC. Check it, then point the app at it or copy what you need.")
        get run_path(run)
        expect(page.at_css(".run-said").text).to include("as at #{said}. Check it")
        expect(page.at_css("#run_details").text).to include(said)
        run.update_columns(state: "failed", failure_reason: "refused", summary: nil)
        RunLog.new(run).console("Failed: 2026-12-26 08:00:00 UTC is after the newest archived WAL")
        get run_path(run)
        expect(page.at_css("#run_failure").text).to include("#{said} is after the newest")
      end

      # The whole second press, by someone in UTC whose zone changes between the two.
      it "is the same moment at Replace's second step, whatever their zone is by then" do
        operator.update!(time_zone: "UTC")
        restore(mode: "replace", zone: "UTC")
        expect(page.css(".pg-dlg-kv dd time").map(&:text)).to eq([ "26 Dec 2026 03:00:00 UTC" ])
        fields = carried
        expect(fields).to include("restore[time]" => "2026-12-26T03:00:00Z", "restore[zone]" => "UTC")
        operator.update!(time_zone: "America/New_York")
        secret, = enrol_second_factor(operator)
        post restore_instance_path(db), params: Rack::Utils.parse_nested_query(fields.to_query).merge(confirm_name: "wrong", second_factor_code: totp_code(secret))
        expect(carried).to eq(fields)
        expect(page.css(".pg-dlg-kv dd time").map(&:text)).to eq([ "26 Dec 2026 03:00:00 UTC" ])
        back = page.css(".svc-df a").find { _1.text == "Back" }["href"]
        post restore_instance_path(db), params: Rack::Utils.parse_nested_query(fields.to_query).merge(confirm_name: "shop", second_factor_code: totp_code(secret))
        expect(started).to eq("2026-12-26 03:00:00")
        expect(flash[:notice]).to eq("Replacing shop on db-1 with its backup as at 26 Dec 2026 03:00:00 UTC.")
        get back
        expect(page.at_css("#restore_time")["value"]).to eq("2026-12-25 22:00:00") # the same moment, in the zone the field has now
      end

      it "names the zone it was typed in at the second step, and refuses digits there" do
        restore(mode: "replace")
        expect(page.at_css(".pg-dlg-kv").text.squish).to include("Restored to26 Dec 2026 03:00:00 New York time (26 Dec 2026 08:00:00 UTC)")
        restore(mode: "replace", step: "confirm")
        expect(flash[:alert]).to eq("Nothing was restored: the page didn't say which moment to go back to. Start again.")
        expect(started).to be_nil
      end
    end
  end
end

require "rails_helper"

# Maintenance on an instance's page, on Instances and on the tunnel's Routes (INSTANCE-MAINTENANCE, FR-6.8, FR-S.2, FR-S.6;
# mockups instance-maintenance*.html): the button only with a route, the badge, one status line in every state, and what
# each dialog says.
#
# MAINTENANCE_DUMPS=<folder> saves each page as it renders, for the pull request's screenshots.
RSpec.describe "Maintenance", :signed_in, type: :request do
  include_context "a tunnel with maintenance"

  let(:image) { "/rails/storage/images/debian13-2026-w51/debian13-2026-w51.ova" }
  let!(:db) { instance!("db-1") }
  let(:totp_secret) { enrol_second_factor(operator).first }
  let(:tab) { "cloudflare_tunnel" }

  def page = Nokogiri::HTML(response.body)

  def text(css) = page.at_css(css)&.text&.squish

  def show(instance = web, **params) = get(instance_path(instance, **params))

  def turn(turn, instance = web, **) = post(maintenance_instance_path(instance), params: { turn:, ** })

  def dump(name)
    return unless ENV["MAINTENANCE_DUMPS"]

    FileUtils.mkdir_p(ENV["MAINTENANCE_DUMPS"])
    File.write(File.join(ENV["MAINTENANCE_DUMPS"], "#{name}.html"), response.body)
  end

  # What the header offers, its reason and its badge.
  def header = [ page.css("a#maintenance_open").reject { _1.ancestors(".act-line").any? }.map { _1.text.squish }.first, text("#maintenance_blocked"), page.css(".top .attention-chip").map { _1.text.squish }.first ]

  # The status line: [ its words, its buttons ].
  def line = page.at_css("#maintenance_line") && [ text("#maintenance_line .msg"), page.css("#maintenance_line .end a").map(&:text) ]

  def dialog = page.css("#maintenance_dialog .svc-db > *").map { _1.text.squish }

  before do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    cloudflare_checked!("example.net", account: "fedcba9876543210fedcba9876543210")
    built = Run.create!(job_type: "image_build", state: "succeeded", parameters: { "family" => "debian13" }, **Run.starter_columns(operator))
    Image.create!(family: "debian13", version: "debian13-2026-w51", state: "built", build_run: built, built_at: 1.week.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64, ova_path: image, promoted_at: 1.day.ago)
    [ web, db, tunnel ].each do |instance|
      ChangeRequest.create!(root: instance.tenant, title: "Request #{instance.name}", state: "applied", merge_sha: "c" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator),
                            files: [ { "write" => { "name" => instance.name, "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "network" => "tenant", "image_ovf" => image } } ])
      instance.update!(ovf_path: image, guest_id: "debian11_64Guest")
    end
    Integration.transaction do
      Integration.for("vsphere").change!(settings: { server: "esxi.lan", user: "svc-console" }, secret: "vsphere-#{'p' * 20}", actor: operator)
      Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator)
    end
    routes!(tunnel, "app.example.net" => "web-1", "www.example.net" => "web-1")
    totp_secret
    OperatorSession.update_all(second_factor_valid_until: 8.hours.from_now)
    get root_path # takes the sign-in's notice, for the screenshots
  end

  # No mechanism is named (screen principles; owner, 2026-12-21).
  after do
    shown = response&.media_type == "text/html" ? page.css("#maintenance_line, #maintenance_dialog, #maintenance_blocked, #route_maintenance, #retire_maintenance, #reboot_page_kept, #reboot_page_lost").map(&:text).join(" ") : ""
    expect(shown.gsub(/with code \d+/, "")).not_to match(/pull request|\bplan\b|\bapply\b|\bADR\b|SSH|cloudflared|worker|config|503/i)
  end

  describe "the button" do
    it "is beside Reboot on every tab, only on an instance that a tunnel routes to" do
      %w[overview services settings].each do |on|
        show(tab: on)
        dump("button") if on == "settings"
        expect([ header, line ]).to eq([ [ "Maintenance", nil, nil ], nil ])
        expect(page.at_css("#maintenance_open")["href"]).to eq(instance_path(web, tab: on, dialog: "maintenance", turn: "on"))
      end
      show(db, tab: "settings")
      dump("no-route")
      expect([ header, line ]).to eq([ [ nil, nil, nil ], nil ])
      expect(page.text).not_to match(/maintenance/i)
      turn("on", db)
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#maintenance_dialog [role=alert]")).to eq("No tunnel of the console's sends a hostname to db-1.")
      expect(switches).to be_empty
    end

    it "says why not on the console's own instance, and without Instance access, on the page and on the post" do
      vm = console_vm_in!
      console = instance!(vm[:name], tenant: vm[:tenant], protected: true)
      routes!(tunnel, "console.example.net" => vm[:name], "app.example.net" => "web-1")
      show(console)
      dump("console")
      expect(header).to eq([ nil, "Runs this console: no maintenance", nil ])
      turn("on", console)
      expect(text("#maintenance_dialog [role=alert]")).to eq("#{vm[:name]} runs this console: no maintenance.")
      Integration.for("vm_access").destroy!
      show
      dump("no-access")
      expect(header).to eq([ nil, "Set up Instance access first", nil ])
      expect(page.at_css("#maintenance_blocked a")["href"]).to include("integrations")
      turn("on")
      expect(text("#maintenance_dialog [role=alert]")).to eq("Set up Instance access first.")
      expect(switches).to be_empty
    end

    it "is offered whatever state the instance is in" do
      web.update!(power_state: "off")
      show
      expect(header.first).to eq("Maintenance")
    end
  end

  describe "the dialog" do
    it "says what visitors get, and the other sites only when the tunnel has some" do
      show(dialog: "maintenance", turn: "on", tab: "settings")
      dump("dialog-on")
      expect(text("#maintenance_dialog h2")).to eq("Turn on maintenance for web-1?")
      expect(dialog.first(2)).to match([ "Visitors to app.example.net and www.example.net get this instead of the app. web-1 keeps running.", /Maintenance page.*JSON/ ])
      expect(page.at_css("#maintenance_others")).to be_nil
      expect(page.css("#maintenance_dialog .svc-df").text.squish).to eq("Cancel Turn on")
      expect(page.at_css("#maintenance_dialog fieldset a")["href"]).to eq("/maintenance-page.html")
      routes!(tunnel, "app.example.net" => "web-1", "www.example.net" => "web-1", "shop.example.net" => "db-1", "team.example.net" => "db-1")
      show(dialog: "maintenance", turn: "on", tab: "settings")
      dump("dialog-on-others")
      expect(dialog.last).to eq("Other sites on the same tunnel, shop.example.net and team.example.net, drop briefly while the tunnel restarts.")
      on!
      show(dialog: "maintenance", turn: "off", tab: "settings")
      dump("dialog-off")
      expect(text("#maintenance_dialog h2")).to eq("Turn off maintenance for web-1?")
      expect(dialog.first).to eq("Visitors to app.example.net and www.example.net get the app again.")
    end

    it "says that a reboot of an instance with its own tunnel shows no page" do
      routes!(web, "own.example.net" => "web-1")
      InstanceService.find_by!(name: "tunnel-1").destroy!
      show(dialog: "maintenance", turn: "on")
      dump("dialog-on-itself")
      expect(dialog.last).to eq("The tunnel runs on web-1 too, so while web-1 reboots visitors get Cloudflare's error, not this.")
    end

    it "turns off what no hostname is left for" do
      on!
      routes!(tunnel, "shop.example.net" => "db-1")
      show(dialog: "maintenance", turn: "off")
      expect(dialog.first).to eq("No tunnel sends a hostname to web-1 now. One added later shows the app.")
      show
      expect(line.first).to start_with("Maintenance is on, but no tunnel sends a hostname here now. On since")
      expect(header).to eq([ "Turn off maintenance", nil, "Maintenance" ])
    end

    it "asks for a code under the 8-hour rule, after what stops it, and starts a run for each tunnel" do
      OperatorSession.update_all(second_factor_valid_until: nil)
      turn("off")
      expect(text("#maintenance_dialog [role=alert]")).to eq("web-1 isn't in maintenance.") # no code is spent on it
      turn("sideways")
      expect(text("#maintenance_dialog [role=alert]")).to eq("Choose on or off.")
      show(tab: "settings", dialog: "maintenance", turn: "on")
      expect_second_factor_form(page.at_css("#maintenance_dialog form"), "turn on maintenance for web-1")
      expect(switches).to be_empty

      second = instance!("tunnel-2", tenant: "edge")
      routes!(second, "www2.example.net" => "web-1")
      post maintenance_instance_path(web), params: { turn: "on", tab: "settings", second_factor_code: totp_code(totp_secret) }
      expect(response).to redirect_to(instance_path(web, tab: "settings"))
      expect(switches.map(&:parameters)).to eq(%w[tunnel-1 tunnel-2].map { { "tenant" => "edge", "instance" => _1, "app" => "web-1", "turn" => "on" } })
      expect(switches.map(&:started_by_label).uniq).to eq([ operator.email ])
      expect(AuditEvent.where(action: "second_factor.step_up_passed").last.changeset).to include("purpose" => "change_maintenance")
      turn("off") # within the 8 hours
      expect(switches.count).to eq(4)
    end

    it "takes another instance's name only from the tunnel that routes to it" do
      on!
      copy!(db, tunnel)
      routes!(tunnel, "app.example.net" => "web-1", "shop.example.net" => "db-1")
      turn("off", web, app: "db-1")
      expect(text("#maintenance_dialog [role=alert]")).to eq("web-1's tunnel has nothing of db-1 now.")
      expect(switches).to be_empty
    end

    it "refuses an instance whose route went while the dialog was open, and never takes the tunnel's own for it" do
      routes!(tunnel, "app.example.net" => "web-1", "own.example.net" => "tunnel-1", "shop.example.net" => "db-1")
      show(tunnel, tab:, dialog: "maintenance", turn: "on", app: "db-1")
      expect(text("#maintenance_dialog h2")).to eq("Turn on maintenance for db-1?")
      routes!(tunnel, "app.example.net" => "web-1", "own.example.net" => "tunnel-1")
      turn("on", tunnel, app: "db-1")
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#maintenance_dialog [role=alert]")).to eq("tunnel-1's tunnel has nothing of db-1 now.")
      expect(switches).to be_empty
      # One that is in maintenance there can still be turned off.
      copy!(db, tunnel)
      found!(tunnel, [ "db-1" ])
      turn("off", tunnel, app: "db-1")
      expect(switches.sole.parameters).to include("app" => "db-1", "turn" => "off")
    end

    it "finds under the lock what changed after the page looked" do
      looks = 0
      allow_any_instance_of(MaintenanceRequest).to receive(:stop).and_wrap_original do |original|
        InstanceService.delete_all if (looks += 1) == 2
        original.call
      end
      turn("on")
      expect(response).to have_http_status(:unprocessable_content)
      expect(switches).to be_empty
      expect(Maintenance.names).to eq([])
    end
  end

  describe "the status line" do
    it "says it is turning on or off, and what it waits for" do
      run = switch!("on", state: "running")
      show(tab: "settings")
      dump("turning-on")
      expect([ header, line ]).to eq([ [ nil, nil, nil ], [ "Turning on maintenance, 1 min", [ "Details" ] ] ])
      expect(page.at_css("#maintenance_line .end a")["href"]).to eq(run_path(run))
      run.update_columns(state: "queued")
      change = Run.create!(job_type: "services_restart", state: "running", root: "edge", parameters: { "tenant" => "edge", "instance" => "tunnel-1" }, **Run.starter_columns(operator))
      show(tab: "settings")
      dump("waiting")
      expect(line.first).to start_with("Maintenance turns on after tunnel-1's running change, 1 min")
      change.update_columns(state: "succeeded")
      Run.create!(job_type: "reboot", state: "running", root: "edge", parameters: { "tenant" => "edge", "instance" => "tunnel-1" }, **Run.starter_columns(operator))
      show
      expect(line.first).to start_with("Maintenance turns on after tunnel-1's running reboot, 1 min")
      run.destroy!
      on!
      switch!("off", state: "running")
      show(tab: "settings")
      dump("turning-off")
      expect([ header, line ]).to eq([ [ nil, nil, "Maintenance" ], [ "Turning off maintenance, 1 min", [ "Details" ] ] ])
    end

    it "is on, with who and since when, until it is off, which it says for 10 minutes" do
      on!
      show(tab: "settings")
      dump("on")
      expect(header).to eq([ "Turn off maintenance", nil, "Maintenance" ])
      expect(line.first).to match(/\AVisitors to app\.example\.net and www\.example\.net see the maintenance page\. On since .+, by jane@example\.com\.\z/)
      expect(line.last).to eq([ "See the page", "Change" ])
      get "/maintenance-page.html"
      Maintenance.sole.update!(on: false, tunnels: [], changed_at: 1.minute.ago)
      switch!("off", state: "succeeded", outcome: "switched")
      found!(tunnel, [])
      show(tab: "settings")
      dump("off")
      expect([ header, line.first ]).to eq([ [ "Maintenance", nil, nil ], "Maintenance is off. Visitors get the app again." ])
      travel 10.minutes
      show
      expect(line).to be_nil
    end

    it "says each failure, what visitors see, and the button for it" do
      { "put_back" => "Maintenance didn't turn on. Visitors still get the app. Details", "unreachable" => "Maintenance didn't turn on: tunnel-1 can't be reached. Details",
        "no_route" => "Maintenance didn't turn on: its route isn't live yet. Details",
        "too_late" => "Maintenance didn't turn on: it waited too long. Visitors still get the app. Details" }.each do |outcome, words|
        switch!("on", outcome:)
        show(tab: "settings")
        dump("on-failed-#{outcome.dasherize}")
        expect([ header, line ]).to eq([ [ nil, nil, nil ], [ words, [ "Retry" ] ] ])
        expect(page.at_css("#maintenance_open")["href"]).to eq(instance_path(web, tab: "settings", dialog: "maintenance", turn: "on"))
        expect(page.at_css("#maintenance_line")["role"]).to eq("alert")
      end
      on!(at: 1.hour.ago)
      found!(tunnel, [ "web-1" ], at: 1.hour.ago)
      switch!("off", outcome: "put_back")
      show(tab: "settings")
      dump("off-failed")
      expect([ header, line ]).to eq([ [ nil, nil, "Maintenance" ], [ "Maintenance didn't turn off. Visitors still see the maintenance page. Details", [ "Retry" ] ] ])
      expect(page.at_css("#maintenance_open")["href"]).to include("turn=off")
    end

    it "says which hostname still shows the app when one of two tunnels failed" do
      second = instance!("tunnel-2", tenant: "edge")
      routes!(tunnel, "app.example.net" => "web-1")
      routes!(second, "www.example.net" => "web-1")
      on!
      switch!("on", state: "succeeded", outcome: "switched", at: 2.minutes.ago)
      switch!("on", on: second, outcome: "unreachable")
      show(tab: "settings")
      dump("partly")
      expect([ header, line ]).to eq([ [ "Turn off maintenance", nil, "Maintenance" ], [ "www.example.net still shows the app: tunnel-2 can't be reached. Details", [ "Retry" ] ] ])
    end

    it "names both ways, never Retry, wherever it isn't known what visitors see" do
      both = [ "Turn on", "Turn off" ]
      switch!("on", reason: "interrupted")
      show(tab: "settings")
      dump("unknown")
      expect([ header, line ]).to eq([ [ nil, nil, "Maintenance unknown" ], [ "The console can't tell what visitors see now. Details", both ] ])
      expect(page.css("#maintenance_line .end a").map { _1["href"][/turn=(\w+)/, 1] }).to eq(%w[on off])
      switch!("on", outcome: "tunnel_down", reason: "tunnel_down")
      show(tab: "settings")
      dump("tunnel-down")
      expect([ header.last, line ]).to eq([ "Maintenance unknown", [ "tunnel-1's tunnel is down, and every site on it. Details", both ] ])
      found!(tunnel, [ "web-1" ])
      show(tab: "settings")
      dump("differ")
      expect([ header.last, line ]).to eq([ "Maintenance unknown", [ "The maintenance page is up, but the console has maintenance off. Which is right?", both ] ])
      copy!(web, tunnel)
      found!(tunnel, [])
      show(tab: "settings")
      dump("differ-off")
      expect(line).to eq([ "Visitors get the app, but the console has maintenance on. Which is right?", both ])
      found!(tunnel, [ "web-1" ], page: false)
      show(tab: "settings")
      dump("silent")
      expect([ header, line ]).to eq([ [ nil, nil, "Maintenance" ], [ "The maintenance page isn't answering. Visitors get an error. Details", both ] ])
    end
  end

  describe "elsewhere" do
    it "is a badge beside the tenant on Instances, which needs no attention" do
      on!
      get instances_path
      dump("list")
      badges = page.css(".tn").to_h { [ _1.at_css("strong").text.squish, _1.at_css(".who small .attention-chip")&.text ] }
      expect(badges).to eq("web-1" => "Maintenance", "db-1" => nil, "tunnel-1" => nil)
      get instances_path(show: "attention")
      expect(page.css(".tn")).to be_empty
    end

    it "is turned off from the tunnel's Routes too, for a retired instance's hostname as well" do
      old = instance!("old-1")
      routes!(tunnel, "app.example.net" => "web-1", "old.example.net" => "old-1", "shop.example.net" => "db-1")
      copy!(web, tunnel)
      copy!(old, tunnel)
      found!(tunnel, %w[old-1 web-1])
      old.update!(removed_at: 1.hour.ago)
      show(tunnel, tab:)
      dump("routes")
      marks = page.css("[data-maintenance]").to_h { [ _1["data-maintenance"], _1.text.squish ] }
      expect(marks).to eq("web-1" => "Maintenance Turn off", "old-1" => "Maintenance Turn off")
      expect(text("#route_old-example-net .who")).to eq("old.example.net to old-1 · 443, HTTPS · retired")
      get page.at_css("[data-maintenance=old-1] a")["href"]
      dump("dialog-off-retired")
      expect(text("#maintenance_dialog h2")).to eq("Turn off maintenance for old-1?")
      expect(dialog.first).to eq("old-1 is retired, so visitors to old.example.net get an error instead of the maintenance page.")
      form = page.at_css("#maintenance_dialog form")
      post form["action"], params: form.css("input[type=hidden]").to_h { [ _1["name"], _1["value"] ] }
      expect(response).to redirect_to(instance_path(tunnel, tab:))
      expect(switches.sole.parameters).to eq({ "tenant" => "edge", "instance" => "tunnel-1", "app" => "old-1", "turn" => "off" })
      show(tunnel, tab:)
      expect(text("[data-maintenance=old-1]")).to eq("Turning off maintenance…")
    end

    # Main's routes have an instance's new name before the console's records do (INSTANCE-RENAME).
    it "is the instance's own on the Routes while its rename is half done, which isn't retired" do
      on!
      ChangeRequest.create!(root: "app", kind: "rename", title: "Rename web-1", state: "failed", merge_sha: "c" * 40, merged_at: Time.current, renamed_from: "web-1", rename_facts: { "dns" => %w[a b] },
                            files: [ { "write" => { "name" => "shop-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "network" => "tenant", "image_ovf" => image }, "moved_from" => "web-1" }, { "delete" => web.instance_file } ],
                            **ChangeRequest.requested_by(operator))
      routes!(tunnel, "app.example.net" => "shop-1")
      show(tunnel, tab:)
      expect(text("#route_app-example-net")).to include("to shop-1").and(satisfy { !_1.include?("retired") })
      expect(text("[data-maintenance=web-1]")).to eq("Maintenance Turn off")
      get page.at_css("[data-maintenance=web-1] a")["href"]
      expect(dialog.first).to eq("Visitors to app.example.net get the app again.")
    end

    it "is told of where a route is added" do
      show(tunnel, tab:, route: "add")
      dump("route-add")
      expect(text("#route_maintenance")).to eq("You can put the instance in maintenance from its page once this is live.")
      on!
      show(tunnel, tab:, route: "add")
      dump("route-add-in-maintenance")
      expect(text("#route_maintenance")).to eq("web-1 is in maintenance, so a hostname sent there shows the maintenance page at first.")
    end

    it "is told of by Reboot: the page stays, or goes down with its tunnel" do
      on!
      show(dialog: "reboot", tab: "settings")
      dump("reboot-kept")
      expect(text("#reboot_page_kept")).to eq("Visitors to app.example.net and www.example.net keep seeing the maintenance page.")
      expect(page.at_css("#reboot_routed, #reboot_page_lost")).to be_nil
      show(tunnel, dialog: "reboot", tab: "settings")
      dump("reboot-tunnel")
      expect(text("#reboot_tunnel")).to eq("Its tunnel carries app.example.net and www.example.net. They are all down until then, and so is web-1's maintenance page.")

      InstanceService.find_by!(name: "tunnel-1").destroy!
      routes!(web, "app.example.net" => "web-1")
      Maintenance.sole.update!(tunnels: [ web.id ])
      found!(web, [ "web-1" ])
      show(dialog: "reboot", tab: "settings")
      dump("reboot-lost")
      expect(text("#reboot_page_lost")).to eq("Its tunnel stops too, so visitors to app.example.net get Cloudflare's error until then, not the maintenance page.")
      expect(page.at_css("#reboot_page_kept, #reboot_tunnel")).to be_nil
    end

    # MAINTENANCE-JSON.
    it "is told of as JSON where that is what visitors get" do
      busy = MaintenanceAnswer.load(MaintenanceAnswer::FIRST)
      on!
      Maintenance.sole.update!(answer: busy.to_h)
      copy!(db, tunnel)
      routes!(tunnel, "app.example.net" => "web-1", "shop.example.net" => "db-1")
      found!(tunnel, %w[web-1 db-1], answers: { "web-1" => busy.digest })
      show(dialog: "reboot", tab: "settings")
      expect(text("#reboot_page_kept")).to eq("Visitors to app.example.net keep getting the maintenance JSON.")
      show(tunnel, dialog: "reboot", tab: "settings")
      expect(text("#reboot_tunnel")).to end_with("and so is web-1's and db-1's maintenance page and JSON.")
      show(dialog: "retire", tab: "settings")
      expect(text("#retire_maintenance")).to eq("app.example.net keeps sending the maintenance JSON until you turn it off on tunnel-1.")
    end

    it "is told of by Retire, with where to turn it off" do
      show(dialog: "retire", tab: "settings")
      expect(page.at_css("#retire_maintenance")).to be_nil
      on!
      show(dialog: "retire", tab: "settings")
      dump("retire")
      expect(text("#retire_maintenance")).to eq("app.example.net and www.example.net keep showing the maintenance page until you turn it off on tunnel-1.")
      expect(page.at_css("#retire_maintenance a")["href"]).to eq(instance_path(tunnel, tab:))
    end

    it "stops a reboot of the tunnel's instance while it switches" do
      run = switch!("on", state: "running")
      show(tunnel, tab: "settings")
      expect(text("#reboot_blocked")).to eq("Reboot after the maintenance switch")
      expect(page.at_css("#reboot_blocked a")["href"]).to eq(run_path(run))
      show
      expect(page.at_css("#reboot_blocked")).to be_nil # the app's own isn't
    end

    it "reads on its run's page and Activity as what it did" do
      titles = { switch!("on", state: "running") => "Turning on maintenance for web-1", switch!("on", state: "succeeded", outcome: "switched") => "Turned on maintenance for web-1",
                 switch!("off", outcome: "put_back") => "Couldn't turn off maintenance for web-1", switch!("off", reason: "switch_not_known", outcome: "unknown") => "Turn off maintenance for web-1" }
      titles.each { |run, title| expect(RunTitle.new(run).to_s).to eq(title) }
      get run_path(titles.keys.last)
      expect(text("h1")).to eq("Turn off maintenance for web-1")
      get other_activity_path
      expect(response.body).to include("Turned on maintenance for web-1")
      Audit.record(actor: operator, action: "maintenance.turned_on", target: web)
      get audit_log_path
      expect(response.body).to include("Maintenance turned on")
    end
  end
end

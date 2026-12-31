require "rails_helper"

# Reboot on an instance's page and in Instances (INSTANCE-REBOOT, FR-2.5, FR-S.6; mockups instance-reboot*.html): the
# button or its short reason, one status line, the dialog with only what applies, and the Settings cards meanwhile.
#
# REBOOT_DUMPS=<folder> saves each page as it renders, for the pull request's screenshots.
RSpec.describe "Reboot", :signed_in, type: :request do
  let(:image) { "/rails/storage/images/debian13-2026-w47/debian13-2026-w47.ova" }
  let(:values) { { "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "network" => "tenant", "image_ovf" => image } }
  let!(:tenant) { new_tenant!("app", posture: "public", root_written: true, interface_identifier: "opt8") }
  let!(:shop) { new_tenant!("shop", root_written: true, interface_identifier: "opt9") }
  let!(:web) { instance!("web-1", ipv4: "10.28.192.4") }
  let!(:db) { instance!("db-1", ipv4: "10.28.192.5") }

  def instance!(name, tenant: "app", **attributes)
    ChangeRequest.create!(root: tenant, title: "Request #{name}", state: "applied", files: [ { "write" => values.merge("name" => name) } ], merge_sha: "c" * 40, merged_at: 1.day.ago,
                          **ChangeRequest.requested_by(operator))
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on", guest_id: "debian11_64Guest", os: "Debian 13",
                     dns_name: "#{name}.example.net", network: "tenant", disk_count: 1, ovf_path: image, observed_at: Time.current, **attributes)
  end

  def page = Nokogiri::HTML(response.body)

  def text(css) = page.at_css(css)&.text&.squish

  def show(instance = web, **params) = get(instance_path(instance, **params))

  def dump(name)
    return unless ENV["REBOOT_DUMPS"]

    FileUtils.mkdir_p(ENV["REBOOT_DUMPS"])
    File.write(File.join(ENV["REBOOT_DUMPS"], "#{name}.html"), response.body)
  end

  let(:totp_secret) { enrol_second_factor(operator).first }

  # A reboot's run as the worker leaves it.
  def reboot!(state: "failed", instance: "web-1", look_only: nil, reason: nil, at: 1.minute.ago, **facts)
    reason ||= facts[:outcome] || "interrupted" if state == "failed"
    Run.create!(job_type: "reboot", root: "app", state:, parameters: { "tenant" => "app", "instance" => instance, "look_only" => look_only }.compact, failure_reason: reason, created_at: at, started_at: (at unless state == "queued"),
                queued_job_id: SecureRandom.uuid, heartbeat_at: at, finished_at: (at if %w[failed succeeded].include?(state)), reboot: facts.stringify_keys.presence, **Run.starter_columns(operator))
  end

  def asked = { asked_at: 2.minutes.ago.utc.iso8601(6) }

  def services!(name, services, tenant: "app") = InstanceService.create!(tenant:, name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)

  def routes(*hosts) = { "cloudflare_tunnel" => { "routes" => hosts.map { |hostname, vm| { "hostname" => hostname, "vm" => vm, "port" => 443, "scheme" => "https" } } } }

  # The header's buttons: [ Reboot, its reason, the state ].
  def header = [ text("a#reboot_open")&.then { _1 if page.at_css(".act-line a#reboot_open").nil? }, text("#reboot_blocked") ]

  # The status line: [ its words, its buttons ].
  def line = [ text("#reboot_line .msg").to_s.sub(/, \d s\b/, ", moments"), page.css("#reboot_line .end a, #reboot_line .end button").map(&:text) ]

  before do
    vm_access!
    built = Run.create!(job_type: "image_build", state: "succeeded", parameters: { "family" => "debian13" }, **Run.starter_columns(operator))
    Image.create!(family: "debian13", version: "debian13-2026-w51", state: "built", build_run: built, built_at: 1.week.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                  ova_path: "/rails/storage/images/debian13-2026-w51/debian13-2026-w51.ova", promoted_at: 1.day.ago)
    Integration.transaction { Integration.for("vsphere").change!(settings: { server: "esxi.lan", user: "svc-console" }, secret: "vsphere-#{'p' * 20}", actor: operator) }
    totp_secret
    OperatorSession.update_all(second_factor_valid_until: 8.hours.from_now)
    get root_path # takes the sign-in's notice, for the screenshots
  end

  # No mechanism is named (screen principles; owner, 2026-12-21).
  after do
    shown = response&.media_type == "text/html" ? page.css("#reboot_line, #reboot_dialog, #reboot_blocked").map(&:text).join(" ") : ""
    expect(shown).not_to match(/pull request|\bplan\b|\bapply\b|\bADR\b|SSH|boot id|worker/i)
  end

  describe "the button" do
    it "is beside Refresh on every tab, and its dialog says what always applies" do
      { "overview" => "Overview", "services" => "Services", "settings" => "Settings" }.each_key do |tab|
        show(tab:)
        dump("button") if tab == "settings"
        expect(header).to eq([ "Reboot", nil ])
        expect(page.at_css("#reboot_open")["href"]).to eq(instance_path(web, tab:, dialog: "reboot"))
        expect(page.at_css("#reboot_line")).to be_nil
      end
      show(tab: "settings", dialog: "reboot")
      dump("dialog-plain")
      expect(text("#reboot_dialog h2")).to eq("Reboot web-1?")
      expect(page.css("#reboot_dialog .svc-db > *").map { _1.text.squish }).to eq([ "web-1 is offline until it's back." ])
      expect(page.css("#reboot_dialog .svc-df").text.squish).to eq("Cancel Reboot")
      expect(page.at_css("#reboot_dialog input:not([type=hidden])")).to be_nil # nothing is typed
    end

    it "has a short reason in its place, linked to what is running, and none in the row menu" do
      run = Run.create!(job_type: "backup_now", state: "running", root: "app", parameters: { "tenant" => "app", "instance" => "web-1" }, **Run.starter_columns(operator))
      show(tab: "settings")
      dump("blocked")
      expect(header).to eq([ nil, "Reboot after the backup" ])
      expect(page.at_css("#reboot_blocked a")["href"]).to eq(run_path(run))
      get instances_path
      menu = ->(instance) { page.css("#instance_#{instance.id} .mr a").map(&:text) }
      expect(menu.(web)).to eq(%w[Resize Services Retire])
      expect(menu.(db)).to eq(%w[Reboot Stop Resize Services Retire])
      expect(page.at_css("#instance_#{db.id} .mr a")["href"]).to eq(instance_path(db, dialog: "reboot"))
      run.update_columns(state: "succeeded")
      web.update!(power_state: "off")
      show
      expect(header).to eq([ nil, nil ])
      expect(text("#start")).to eq("Start") # in its place (INSTANCE-POWER)
    end

    it "refuses the console's own instance on the page and on the post" do
      vm = console_vm_in!
      console = Instance.create!(tenant: vm[:tenant], name: vm[:name], address: "module.#{vm[:name]}", in_git: true, in_state: true, power_state: "on", protected: true, observed_at: Time.current)
      show(console)
      dump("console")
      expect(header).to eq([ nil, "Runs this console: reboot it in ESXi" ])
      post reboot_instance_path(console)
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#reboot_dialog [role=alert]")).to eq("#{vm[:name]} runs this console: reboot it in ESXi.")
      expect(Run.where(job_type: "reboot")).to be_empty
    end
  end

  describe "the dialog" do
    it "names the hostnames that go down, the tunnel it runs, and a GitHub job, each only when it applies" do
      services!("lb-1", routes([ "www.example.net", "web-1" ], [ "app.example.net", "web-1" ], [ "one.example.net", "db-1" ]), tenant: "legacy/fleet")
      show(dialog: "reboot", tab: "settings")
      dump("dialog")
      expect(text("#reboot_routed")).to eq("app.example.net and www.example.net are down until then.")
      expect(page.at_css("#reboot_tunnel, #reboot_job, #reboot_again")).to be_nil

      services!("db-1", routes(*%w[a b c d].map { [ "#{_1}.example.net", "web-2" ] }))
      RunnerRead.create!(tenant: "app", name: "db-1", state: "busy", read_at: 1.minute.ago)
      show(db, dialog: "reboot")
      dump("dialog-tunnel-job")
      expect(text("#reboot_routed")).to eq("one.example.net is down until then.")
      expect(text("#reboot_tunnel")).to eq("Its tunnel carries a.example.net, b.example.net and 2 more. They are all down until then.")
      expect(text("#reboot_job")).to eq("A GitHub job is running on it and will be cut off.")
      InstanceService.find_by(name: "db-1").update!(services: routes([ "a.example.net", "web-2" ]))
      show(db, dialog: "reboot")
      expect(text("#reboot_tunnel")).to eq("Its tunnel carries a.example.net. It is down until then.")
    end

    it "starts the reboot, back on its tab, with who asked in the audit log; a second press starts nothing" do
      post reboot_instance_path(web, tab: "settings")
      expect(response).to redirect_to(instance_path(web, tab: "settings"))
      run = Run.where(job_type: "reboot").sole
      expect(run).to have_attributes(state: "queued", root: "app", parameters: { "tenant" => "app", "instance" => "web-1" }, started_by_label: operator.email)
      expect(AuditEvent.where(action: "instance.reboot_requested").sole).to have_attributes(actor_label: operator.email, target_label: "web-1 in app", changeset: { "run" => run.id })
      post reboot_instance_path(web)
      expect(response).to have_http_status(:unprocessable_content)
      expect(Run.where(job_type: "reboot").count).to eq(1)
      get audit_log_path
      expect(response.body).to include("Reboot requested")
    end

    it "asks for a code under the 8-hour rule, naming the instance, and does nothing without one" do
      OperatorSession.update_all(second_factor_valid_until: nil)
      show(tab: "settings", dialog: "reboot")
      expect_second_factor_form(page.at_css("#reboot_dialog form"), "reboot web-1")
      expect(Run.where(job_type: "reboot")).to be_empty
      post reboot_instance_path(web), params: { second_factor_code: totp_code(totp_secret) }
      expect(Run.where(job_type: "reboot").count).to eq(1)
      post reboot_instance_path(db) # within the 8 hours
      expect(Run.where(job_type: "reboot").count).to eq(2)
      expect(AuditEvent.where(action: "second_factor.step_up_passed").last.changeset).to include("purpose" => "reboot_instance")
    end

    it "says what stops it before it asks for a code, and spends none" do
      OperatorSession.update_all(second_factor_valid_until: nil)
      web.update!(power_state: "off")
      post reboot_instance_path(web), params: { second_factor_code: totp_code(totp_secret) }
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#reboot_dialog [role=alert]")).to eq("web-1 is powered off.")
      expect(AuditEvent.where(action: "second_factor.step_up_passed")).to be_empty
    end

    it "finds under the lock what started after the page looked, too" do
      looks = 0
      allow_any_instance_of(RebootRequest).to receive(:stop).and_wrap_original do |original|
        reboot!(state: "queued") if (looks += 1) == 2
        original.call
      end
      post reboot_instance_path(web)
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#reboot_dialog [role=alert]")).to eq("The reboot is still running. Reboot web-1 when that's done.")
    end

    it "takes nothing else from the browser" do
      post reboot_instance_path(web), params: { look_only: "1", instance: "db-1", tenant: "shop" }
      expect(Run.where(job_type: "reboot").sole.parameters).to eq({ "tenant" => "app", "instance" => "web-1" })
    end

    it "says what started while it was open, and does nothing" do
      change = ChangeRequest.create!(root: "app", kind: "resize", title: "Resize web-1", state: "applying", files: [ { "write" => values.merge("name" => "web-1") } ],
                                     plan_hash: "p" * 64, head_sha: "b" * 40, approved_plan_hash: "p" * 64, approved_head_sha: "b" * 40, approved_by_label: operator.email, approved_at: Time.current, **ChangeRequest.requested_by(operator))
      Run.create!(job_type: "apply", state: "running", root: "app", parameters: { "root" => "app", "change_request" => change.id }, turn_roots: [ "app" ], **Run.starter_columns(operator))
      post reboot_instance_path(web, tab: "settings")
      dump("dialog-raced")
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#reboot_dialog [role=alert]")).to eq("web-1 is being resized. Reboot it when that's done.")
      expect(page.at_css("#reboot_dialog button[type=submit]")["disabled"]).to be_present
      expect(Run.where(job_type: "reboot")).to be_empty
      show(db)
      dump("blocked-neighbour")
      expect(header).to eq([ nil, "Reboot after web-1's resize" ])
      expect(page.at_css("#reboot_blocked a")["href"]).to eq(change_request_path(change))
    end
  end

  describe "in progress" do
    it "says it is rebooting, in the header, its line and Instances, and the Settings cards wait" do
      run = reboot!(state: "running", **asked)
      show(tab: "settings")
      dump("running")
      expect(text("#instance_state")).to eq("Rebooting")
      expect(line).to eq([ "Rebooting, 1 min", [ "Details" ] ])
      expect(page.at_css("#reboot_line a")["href"]).to eq(run_path(run))
      expect(header).to eq([ nil, nil ])
      expect(page.css("#resize_blocked, #rebuild_blocked, #move_blocked, #retire_blocked").map(&:text)).to eq([ "After the reboot" ] * 4)
      show(tab: "settings", dialog: "resize")
      expect(page.at_css("#resize_dialog")).to be_nil
      web.update!(disk_count: 2)
      show(tab: "settings")
      expect(text("#move_blocked")).to eq("Can't move with volumes") # its own reason stays

      get instances_path
      dump("list")
      expect(page.at_css("#instance_#{web.id} .stt").then { [ _1["class"], _1.text.squish ] }).to eq([ "stt run", "Rebooting" ])
      expect(page.css("#instance_#{web.id} .mr a").map(&:text)).to eq(%w[Resize Services Retire])
      get instances_path(show: "attention")
      expect(page.at_css("#instance_#{web.id}")).to be_nil # it needs no look for that
    end

    it "says it waits for a check that reads the instance" do
      Run.create!(job_type: "service_check", state: "running", root: "app", parameters: { "tenant" => "app", "instance" => "web-1" }, **Run.starter_columns(Audit::SYSTEM))
      reboot!(state: "queued")
      show
      dump("waiting")
      expect(line).to eq([ "Reboot starts after the running check, 1 min. Nothing starts now: see why", [ "Details" ] ]) # no worker has ever been heard of
      Heartbeat.beat!("worker")
      show
      expect(line).to eq([ "Reboot starts after the running check, 1 min", [ "Details" ] ])
      expect(text("#instance_state")).to eq("Running")
    end

    it "keeps an open resize's own line" do
      ChangeRequest.create!(root: "app", kind: "resize", title: "Resize web-1", state: "waiting_for_approval", files: [ { "write" => values.merge("name" => "web-1") } ], **ChangeRequest.requested_by(operator))
      reboot!(state: "running")
      show(tab: "settings")
      expect(text("#resize_state")).to include("Resize is ready for your approval")
      expect(text("#retire_blocked")).to eq("After the resize")
    end

    it "refuses a backup meanwhile" do
      allow(Integration).to receive(:for).and_call_original
      %w[vm_access backup_bucket].each { |provider| allow(Integration).to receive(:for).with(provider).and_return(instance_double(Integration, set_up?: true)) }
      services!("web-1", { "postgres" => {}, "backup_agent" => { "method" => "pg_dump", "databases" => [ "app" ] } })
      reboot!(state: "running")
      post back_up_now_instance_path(web)
      expect(flash[:alert]).to eq("web-1 is rebooting: back it up when that's done.")
      rebuild = RebuildRequest.new(instance: web, confirm_name: "web-1")
      allow(rebuild).to receive_messages(blocked: nil, data_on_system_disk: [])
      expect(rebuild.back_up!(actor: operator)).to be_nil
      expect(rebuild.errors[:base]).to eq([ "web-1 is rebooting: back it up when that's done." ])
      expect(Run.where(job_type: "backup_now")).to be_empty
    end
  end

  describe "how it ended" do
    def back(**) = { **asked, outcome: "back", back_at: 1.minute.ago.utc.iso8601, away_seconds: 48, checked: true, ** }

    it "is back for 10 minutes, with how long it was away" do
      reboot!(state: "succeeded", **back)
      show
      dump("back")
      expect(line).to eq([ "web-1 is back. It was away for 48 seconds.", [ "Details" ] ])
      expect(header).to eq([ "Reboot", nil ])
      travel 10.minutes
      show
      expect(page.at_css("#reboot_line")).to be_nil
    end

    it "links to its services check when that may not have started" do
      services!("web-1", { "docker" => {} })
      reboot!(**back(checked: nil), reason: "interrupted")
      show
      dump("back-unchecked")
      expect(line.first).to eq("web-1 is back. It was away for 48 seconds. Its services check may not have started: Check now")
      expect(page.at_css("#reboot_line .msg a")["href"]).to eq(instance_path(web, tab: "services"))
    end

    it "says each other ending with its button, the header's Reboot only where the instance is known to run" do
      { "not_rebooted" => [ "web-1 was not rebooted: its VMware Tools isn't running. Details", [ "Retry" ], nil, "Running" ],
        "still_running" => [ "web-1 was asked to reboot but is still running. It may yet restart. Details", [ "Retry" ], nil, "Running" ],
        "not_back" => [ "web-1 isn't back after 10 minutes. Look at its console in ESXi. Details", [ "Check again" ], nil, "Not answering" ],
        "no_sign_in" => [ "web-1 restarted, but the console can't sign in to it. Details", [ "Check again" ], "Reboot", "Running" ],
        "not_known" => [ "web-1 is running. The console can't tell whether it restarted.", [ "Details" ], "Reboot", "Running" ],
        "lost" => [ "web-1 was asked to reboot, but the console can't tell whether it's back. Details", [ "Check again" ], nil, "Unknown" ] }.each do |outcome, (words, buttons, button, state)|
        reboot!(outcome:, **(outcome == "not_rebooted" ? { why: "its VMware Tools isn't running" } : asked))
        show
        dump(outcome.dasherize)
        expect(line).to eq([ words, buttons ])
        expect(header).to eq([ button, nil ])
        expect(text("#instance_state")).to eq(state)
        expect(page.at_css("#reboot_line")["role"]).to eq(%w[no_sign_in not_known].include?(outcome) ? "status" : "alert")
      end
    end

    it "opens the dialog again with Retry, which warns only when the first request may still act" do
      reboot!(outcome: "not_rebooted", why: "a backup is running on it")
      show(tab: "settings", dialog: "reboot")
      expect(page.at_css("#reboot_open")["href"]).to eq(instance_path(web, tab: "settings", dialog: "reboot"))
      expect(page.at_css("#reboot_again")).to be_nil
      reboot!(outcome: "still_running", **asked)
      show(dialog: "reboot")
      dump("dialog-again")
      expect(text("#reboot_again")).to eq("The first request may still restart it too.")
    end

    it "gives the reason in Retry's place while something stops it" do
      reboot!(outcome: "not_rebooted", why: "it is powered off")
      web.update!(power_state: "off")
      show
      expect(line).to eq([ "web-1 was not rebooted: it is powered off.", [ "Details" ] ])
      expect(header).to eq([ nil, nil ])
      expect(text("#start")).to eq("Start") # what it needs first (INSTANCE-POWER)
    end

    it "looks again without restarting anything, and says so while it looks" do
      reboot!(outcome: "not_back", boot_id: "b" * 8, stopped_at: Time.current.utc.iso8601, **asked)
      show
      form = page.at_css("#reboot_line form")
      post form["action"]
      expect(response).to redirect_to(instance_path(web, tab: "overview"))
      run = Run.where(job_type: "reboot").order(:id).last
      expect(run).to have_attributes(state: "queued", parameters: include("look_only" => true), reboot: include("asked_at", "boot_id", "stopped_at"))
      expect(run.reboot).not_to have_key("outcome")
      expect(AuditEvent.where(action: "instance.reboot_requested")).to be_empty
      show(tab: "settings")
      dump("checking")
      expect(line).to eq([ "Checking whether web-1 is back, moments", [ "Details" ] ])
      expect(page.at_css("#resize_blocked")).to be_nil # nothing restarts
      post check_reboot_instance_path(db) # none was ever asked for
      expect(Run.where(job_type: "reboot").count).to eq(2)
    end

    it "reads on its run's page and Activity as what it did" do
      failed = reboot!(outcome: "not_back", **asked)
      get run_path(failed)
      expect(text("h1")).to eq("Reboot web-1")
      expect(RunTitle.new(reboot!(outcome: "not_rebooted")).to_s).to eq("Couldn't reboot web-1")
      expect(RunTitle.new(reboot!(state: "running")).to_s).to eq("Rebooting web-1")
      expect(RunTitle.new(reboot!(state: "succeeded", **back)).to_s).to eq("Rebooted web-1")
      expect(RunTitle.new(reboot!(state: "succeeded", look_only: true, **back)).to_s).to eq("Checked whether web-1 is back")
      get other_activity_path
      expect(response.body).to include("Rebooted web-1") # it belongs to no change
    end
  end
end

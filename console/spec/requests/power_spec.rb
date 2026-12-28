require "rails_helper"

# Stop and Start on an instance's page, in Instances and on the Overview (INSTANCE-POWER, FR-2.5, FR-S.6; mockups power-*.html).
#
# POWER_DUMPS=<folder> saves pages as they render, for the pull request's screenshots.
RSpec.describe "Stop and Start", :signed_in, type: :request do
  let!(:tenant) { overview_tenant!("shop") }
  let!(:web) { overview_vm!("web-1", "shop", ipv4: "10.28.192.4", os: "Debian 13", services: { "docker" => {} }) }
  let!(:db) { overview_vm!("db-1", "shop", ipv4: "10.28.192.6", os: "Debian 13") }
  let(:run) { Run.create!(job_type: "service_check", state: "succeeded", root: "shop", parameters: { "tenant" => "shop", "instance" => "web-1" }, **Run.starter_columns(Audit::SYSTEM)) }

  before do
    Heartbeat.beat!("worker")
    Integration.transaction { Integration.for("vsphere").change!(settings: { server: "esxi.lan", user: "svc-console" }, secret: "vsphere-#{'p' * 20}", actor: operator) }
    ServiceCheck.create!(tenant: "shop", name: "web-1", run:, state: "in_sync", checked_at: 3.hours.ago)
    vm_access!
    enrol_second_factor(operator)
    OperatorSession.update_all(second_factor_valid_until: 8.hours.from_now)
    get root_path # takes the sign-in's notice
  end

  def page = Nokogiri::HTML(response.body)

  def text(css) = page.at_css(css)&.text&.squish

  def show(instance = web, **) = get(instance_path(instance, **))

  def dump(name) = ENV["POWER_DUMPS"] && File.write(File.join(ENV["POWER_DUMPS"], "#{name}.html"), response.body)

  def header = page.css(".top .ax > a, .top .ax > form, .top .ax > .act-why").map { _1.text.squish }

  def menu = page.css(".top .mr li").map { _1.text.squish }

  def row_menu(instance = web) = (get instances_path) && page.css("#instance_#{instance.id} .mr li").map { _1.text.squish }

  def line = [ text("#power_line .msg").to_s.sub(/, \d s\b/, ", moments"), page.css("#power_line .end a, #power_line .end button").map(&:text) ]

  def power!(turn: "off", state: "failed", reason: nil, look_only: nil, at: 1.minute.ago, **facts)
    reason ||= facts[:outcome] || "interrupted" if state == "failed"
    Run.create!(job_type: "power", root: "shop", state:, parameters: { "tenant" => "shop", "instance" => "web-1", "turn" => turn, "look_only" => look_only }.compact, failure_reason: reason, created_at: at,
                queued_job_id: SecureRandom.uuid, heartbeat_at: at, finished_at: (at if Run::FINISHED.include?(state)), power: facts.stringify_keys.presence, **Run.starter_columns(operator))
  end

  def stopped!(at: 2.hours.ago) = web.update!(power_state: "off", ipv4: nil, stopped_at: at, stopped_by_label: operator.email)

  it "has Stop in the menu of one that runs, and its dialog says what goes down until it is started" do
    InstanceService.find_by!(name: "db-1").update!(state: "generated", services: { "cloudflare_tunnel" => { "routes" => [ { "hostname" => "shop.example.com", "vm" => "web-1", "port" => 443, "scheme" => "https" } ] } })
    show
    dump("running")
    expect([ header, menu ]).to eq([ %w[Reboot Maintenance], %w[Stop Refresh] ])
    get page.at_css("#stop_open")["href"]
    dump("stop-dialog")
    expect(text("#stop_dialog h2")).to eq("Stop web-1?")
    expect(page.css("#stop_dialog .svc-db p").map { _1.text.squish }).to eq([ "web-1 is offline until you start it.", "shop.example.com is down until then." ])

    show(db, dialog: "stop")
    expect(text("#stop_tunnel")).to eq("Its tunnel carries shop.example.com. It is down until then.")
    InstanceService.find_by!(name: "web-1").update!(services: { "github_runner" => {} })
    show(dialog: "stop")
    expect(text("#stop_runner")).to eq("GitHub jobs wait for its runner until then.")
  end

  it "asks for a code first, as Reboot does, and then stops it by a run of the worker's" do
    OperatorSession.update_all(second_factor_valid_until: nil)
    expect { [ stop_instance_path(web), start_instance_path(db.tap { _1.update!(power_state: "off") }) ].each { |path| post(path) && expect(response).to(have_http_status(:forbidden)) } }.not_to change(Run, :count)
    OperatorSession.update_all(second_factor_valid_until: 8.hours.from_now)
    made = { "name" => "web-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "network" => "tenant", "image_ovf" => "/rails/storage/images/a/a.ova" }
    ChangeRequest.create!(root: "shop", title: "Request web-1", state: "applied", files: [ { "write" => made } ], merge_sha: "c" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator)) # the console's, so it can be resized
    post stop_instance_path(web), params: { tab: "settings" }
    expect(response).to redirect_to(instance_path(web, tab: "settings"))
    expect(Run.where(job_type: "power").sole.parameters).to include("turn" => "off")
    show(tab: "settings")
    expect(line).to eq([ "Waiting to stop, moments", [ "Details" ] ])
    expect(header).to eq([]) # nothing else while it goes on
    expect(page.text).to include("After the stop") # Resize and the others wait
    Run.where(job_type: "power").update_all(state: "running")
    show
    expect(text(".top p")).to eq("Stopping in shop")
    get instances_path
    expect(text("#instance_#{web.id} .stt")).to eq("Stopping")
  end

  it "has Start in Reboot's place on one that is off, and in its row's menu, and starts it" do
    stopped!
    show
    dump("stopped")
    expect([ header, menu ]).to eq([ %w[Start], %w[Refresh] ])
    expect(text(".top p")).to eq("Stopped in shop")
    expect(row_menu).to eq(%w[Start Resize Services Retire])
    dump("instances")
    expect(row_menu(db)).to eq(%w[Reboot Stop Resize Services Retire])
    post start_instance_path(web)
    expect(response).to redirect_to(instance_path(web, tab: "overview"))
    show
    expect(line).to eq([ "Waiting to start, moments", [ "Details" ] ])
    Run.where(job_type: "power").update_all(state: "running")
    show
    expect(text(".top p")).to eq("Starting in shop")
  end

  it "says why it can't be stopped or started now, in the dialog, the button's place and the answer to a form" do
    busy = Run.create!(job_type: "services_restart", state: "running", root: "shop", parameters: { "tenant" => "shop", "instance" => "web-1" }, **Run.starter_columns(operator))
    show
    expect(menu).to eq(%w[Refresh])
    post stop_instance_path(web)
    expect(response).to have_http_status(:unprocessable_content)
    expect(text("#stop_dialog [role=alert]")).to eq("The services restart is still running. Stop web-1 when that's done.")
    stopped!
    show
    expect(text("#start_blocked")).to eq("Start after the services restart")
    expect(page.at_css("#start_blocked a")["href"]).to eq(run_path(busy))
    expect(row_menu).not_to include("Start")
    post start_instance_path(web)
    follow_redirect!
    expect(page.text).to include("Not started. The services restart is still running. Start web-1 when that's done.")
  end

  it "says it when something started between the look and the press" do
    allow_any_instance_of(PowerRequest).to receive(:submit!) { |request| request.errors.add(:base, "The resize is still running.") && nil }
    post stop_instance_path(web)
    expect(text("#stop_dialog [role=alert]")).to eq("The resize is still running.")
  end

  it "says how it ended, with Retry or Check again" do
    { { outcome: "not_stopped", why: "a backup is running on it" } => [ "web-1 was not stopped: a backup is running on it. Details", %w[Retry] ],
      { outcome: "still_on", asked_at: 20.minutes.ago.utc.iso8601(6) } => [ "web-1 was asked to stop but is still running after 10 minutes. It may yet stop. Its power is never cut from here. Details", %w[Retry] ],
      { asked_at: 20.minutes.ago.utc.iso8601(6) } => [ "web-1 was asked to stop, but the console can't tell whether it did. Details", [ "Check again" ] ] }.each do |facts, shown|
      power!(**facts)
      show
      expect(line).to eq(shown)
    end
    post page.at_css("#power_line form")["action"]
    expect(Run.last).to have_attributes(job_type: "power", parameters: include("look_only" => true, "turn" => "off"), power: { "asked_at" => be_present })
    show
    expect(line.first).to eq("Checking whether web-1 is off, moments")
    Run.last.update_columns(state: "failed", failure_reason: "still_on", power: { "asked_at" => 20.minutes.ago.utc.iso8601(6), "outcome" => "still_on" })
    show(dialog: "stop")
    expect(text("#stop_again")).to eq("The first request may still stop it too.")

    power!(state: "succeeded", outcome: "done", done_at: 1.minute.ago.utc.iso8601)
    stopped!(at: 1.minute.ago)
    show
    expect(line).to eq([ "web-1 is off.", [ "Details" ] ])
    power!(turn: "on", outcome: "not_started", why: "vSphere refused it")
    show
    expect(line).to eq([ "web-1 was not started: vSphere refused it. Details", %w[Retry] ])
    expect(page.at_css("#power_line form")["action"]).to eq(start_instance_path(web))
    Run.create!(job_type: "services_restart", state: "running", root: "shop", parameters: { "tenant" => "shop", "instance" => "web-1" }, **Run.starter_columns(operator))
    show
    expect([ line.last, text("#start_blocked") ]).to eq([ [ "Details" ], "Start after the services restart" ])
  end

  it "looks at a start that wasn't seen, and waits its turn behind a check" do
    stopped!
    power!(turn: "on", outcome: "not_up", asked_at: 20.minutes.ago.utc.iso8601(6))
    show
    post page.at_css("#power_line form")["action"]
    show
    expect(line.first).to eq("Checking whether web-1 is running, moments")
    Run.where(job_type: "power").delete_all
    Run.create!(job_type: "size_check", state: "running", root: "shop", parameters: { "tenant" => "shop", "instance" => "web-1" }, **Run.starter_columns(operator))
    { "off" => "Stop", "on" => "Start" }.each do |turn, word|
      power!(turn:, state: "queued")
      show
      expect(line.first).to eq("#{word} waits for what is running on it, 1 min")
    end
  end

  # What stops an instance again after a change that turned it on (Runs::ApplyJob#left_off): nobody pressed anything.
  it "is among what needs the owner when the stop after a change didn't happen, until it is off or asked for again" do
    things = -> { (get root_path) && page.css("#needs_you a").map { |a| [ a.at_css("strong").text, a.at_css("small").text, a["href"] ] } }
    failed = power!(outcome: "not_stopped", why: "a backup was still running on it after 2 hours")
    failed.update_columns(parameters: failed.parameters.merge("change_request" => 987), started_by_type: "system", started_by_id: nil, started_by_label: "system")
    item = [ "Couldn't stop web-1", "web-1 was not stopped: a backup was still running on it after 2 hours.", instance_path(web) ]
    expect(things.call).to eq([ item ])
    expect(page.css(".bell-item").map { _1["href"] }).to eq([ instance_path(web) ])
    show
    expect(line.last).to eq(%w[Details Retry]).or eq(%w[Retry])
    web.update!(power_state: "off", stopped_at: 1.hour.ago)
    expect(things.call).to be_empty
    web.update!(power_state: "on", stopped_at: nil)
    failed.update_columns(failure_reason: "interrupted", power: nil) # its worker was killed before it asked
    expect(things.call.sole.first(2)).to eq([ "Couldn't stop web-1", "web-1 was not stopped." ])
    power!(state: "queued", at: Time.current)
    expect(things.call).to be_empty
  end

  it "is among what needs the owner when one stopped from the console didn't start, until it is on or asked for again" do
    things = -> { (get root_path) && [ page.css("#needs_you a").map { |a| [ a.at_css("strong").text, a.at_css("small").text, a["href"] ] }, page.css(".bell-item").map { _1["href"] } ] }
    stopped!
    power!(state: "succeeded", outcome: "done", at: 2.hours.ago, done_at: 2.hours.ago.utc.iso8601)
    expect(things.call).to eq([ [], [] ])
    power!(turn: "on", outcome: "not_started", why: "vSphere refused it")
    shown = [ [ [ "Couldn't start web-1", "web-1 was not started: vSphere refused it.", instance_path(web) ] ], [ instance_path(web) ] ]
    expect(things.call).to eq(shown)
    web.update!(power_state: "on", stopped_at: nil)
    expect(things.call).to eq([ [], [] ])
    stopped!
    expect(things.call).to eq(shown)
    power!(turn: "on", state: "queued", at: Time.current)
    expect(things.call).to eq([ [], [] ])
  end

  it "says on its page that a change has it on, until it is stopped again" do
    change = ChangeRequest.new(root: "shop", title: "Rebuild web-1", kind: "rebuild", state: "applied", files: [], target_path: "tf-config/tenants/shop/instance_web-1.tf", **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
    web.update!(stop_owed_for: change.id)
    show
    expect(text("#power_owed")).to eq("web-1 was off before it was rebuilt. It stays on until its services are installed, then it is stopped again.")
    change.update_columns(kind: "resize")
    show
    expect(text("#power_owed")).to eq("web-1 was off before change ##{change.id}. It is stopped again once that is done.")
    power!(state: "running", at: Time.current)
    show
    expect(page.at_css("#power_owed")).to be_nil
  end

  describe "one stopped from the console" do
    before { SizeSample.where(name: "web-1").update_all(taken_at: 5.hours.ago) }

    it "shows its health as it was last known, in grey, with when that was read" do
      stopped!
      show
      expect(text("[aria-labelledby=health_heading] .ch span")).to eq("Last read about 3 hours ago, before it stopped")
      expect(page.css(".hrs .ico").map { _1["class"] }.uniq).to eq([ "ico gry" ])
      expect(page.css(".hrs .ub .was").size).to eq(1)
      expect(text("#health_services small")).to eq("As they should be")
      expect(page.at_css("#needs_you_banner")).to be_nil
      ServiceCheck.delete_all
      SizeSample.delete_all
      show
      expect(text("[aria-labelledby=health_heading] .ch span")).to eq("Last read about 2 hours ago, before it stopped")
    end

    it "isn't among what needs the owner, nor is what fails only because it is off; one that went off by itself still is" do
      stopped!
      web.update!(fleet_host_id: 7, fleet_liveness: "offline", fleet_read_at: 1.hour.ago)
      InstanceService.find_by!(name: "web-1").update!(services: { "docker" => {}, "fleet_agent" => {} })
      %w[docker_read size_check].each { |type| Run.create!(job_type: type, state: "failed", failure_reason: "exit_status", root: "shop", parameters: { "tenant" => "shop", "instance" => "web-1" }, finished_at: 1.hour.ago, **Run.starter_columns(Audit::SYSTEM)) }
      SizeSample.where(name: "web-1").update_all(taken_at: 9.days.ago)
      get root_path
      dump("overview")
      expect([ text("h1"), page.at_css(".bell-badge") ]).to eq([ "Everything is running well", nil ])
      expect(page.at_css("#unchecked")).to be_nil
      expect(page.text).to include("1 off")
      web.update!(stopped_at: nil)
      get root_path
      expect(page.css("#needs_you strong").map(&:text)).to include("web-1 is off")
    end

    # What each place says of it: the Overview's list and heading, the bell, its own row and its tenant's, its tabs and banner.
    def said
      get root_path
      overview = [ page.css("#needs_you strong").map(&:text), text("h1"), page.at_css(".bell-badge")&.text ]
      rows = [ instances_path, tenants_path, tenant_path("shop") ].map { get(_1) && page.css(".stt.bad, .stt.warn").map { |status| status.text.squish } }
      show
      [ *overview, *rows, page.css(".tabs a").map { _1.text.squish }.grep(/need/), text("#needs_you_banner strong") ]
    end

    it "leaves out what its services and backup checks found before it stopped, until it is started, but not on its own page" do
      InstanceService.find_by!(name: "web-1").update!(services: { "docker" => {}, "postgres" => {}, "backup_agent" => { "backup_agent_method" => "pg_dump" } })
      { "drifted" => 2, "failed" => 0 }.each do |state, changed_tasks|
        [ ServiceCheck, BackupCheck ].each(&:delete_all)
        ServiceCheck.create!(tenant: "shop", name: "web-1", run:, state:, changed_tasks:, checked_at: 150.minutes.ago)
        BackupCheck.create!(tenant: "shop", name: "web-1", run:, kind: "status", state: state == "failed" ? "failed" : "problem", summary: "The last backup is 3 days old", checked_at: 150.minutes.ago)
        BackupCheck.create!(tenant: "shop", name: "web-1", run:, kind: "restore_test", state: "failed", summary: "The copy couldn't be read", checked_at: 150.minutes.ago)
        web.update!(power_state: "on", stopped_at: nil)
        on = said
        expect(on.first.size).to eq(3)
        expect(on).to all(be_present)

        stopped!
        expect(said).to eq([ [], "Everything is running well", nil, [], [], [], [], nil ])
        expect(page.css("#health_services .ico, #health_backups .ico").map { _1["class"] }).to all(match(/amb|red/))

        web.update!(stopped_at: nil) # it went off by itself
        expect(said.first).to include("web-1 is off", *on.first)
        web.update!(power_state: "on")
        expect(said).to eq(on)
      end
    end

    it "leaves out a check that didn't run to its end before it stopped, too" do
      failed = %w[service_check backup_check size_check].map { |type| Run.create!(job_type: type, state: "failed", failure_reason: "exit_status", root: "shop", parameters: { "tenant" => "shop", "instance" => "web-1" }, created_at: 4.hours.ago, finished_at: 4.hours.ago, **Run.starter_columns(Audit::SYSTEM)) }
      SizeSample.where(name: "web-1").delete_all
      get root_path
      expect(text("main")).to include("The last size check of web-1 failed.")
      stopped!
      get root_path
      expect(text("h1")).to eq("Everything is running well")
      expect(text("main")).not_to include("of web-1 failed")
      expect(failed.map { _1.reload.state }.uniq).to eq([ "failed" ])
    end

    it "still says that its disk is nearly full, and that its database has no backup" do
      InstanceService.find_by!(name: "web-1").update!(services: { "docker" => {}, "postgres" => {} })
      SizeSample.where(name: "web-1", subject: "/").update_all(bytes: 38.gigabytes, capacity: 40.gigabytes)
      stopped!
      get root_path
      expect(page.css("#needs_you strong").map(&:text)).to contain_exactly("web-1 has no backup", match(/disk/))
    end
  end
end

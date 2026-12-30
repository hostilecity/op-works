require "rails_helper"

# The instance page's Settings tab (SETTINGS-TAB, FR-2.3, FR-7.2, FR-S.6; mockups settings-tab*.html): one line and one
# button per setting, each button's dialog with only what applies, and one status line while an action is under way or once
# it failed. The Image card and Rebuild are rebuild_spec.rb's; Move's refusals, move_spec.rb's.
#
# SETTINGS_DUMPS=<folder> saves each page as it renders, for the pull request's screenshots.
RSpec.describe "Settings tab", :signed_in, type: :request do
  let(:image) { "/rails/storage/images/debian13-2026-w47/debian13-2026-w47.ova" }
  let(:volumes) { %w[data logs].each_with_index.map { |name, i| { "name" => name, "size_gb" => 10, "unit" => i + 1, "path" => "volumes/db-1/#{name}.vmdk" } } }
  let(:base) { { "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.com", "disk_label" => "disk0", "network" => "tenant", "image_ovf" => image } }
  let(:db_values) { base.merge("name" => "db-1", "disk_uuid" => true, "mac_address" => "00:50:56:00:00:01", "volumes" => volumes) }
  let(:web_values) { base.merge("name" => "web-1", "mac_address" => "00:50:56:00:00:02") }
  let!(:fleet) { new_tenant!("fleet", posture: "public", root_written: true, interface_identifier: "opt8") }
  let!(:db) { instance!("db-1", db_values, disk_count: 3, ipv4: "10.28.16.5") }
  let!(:web) { instance!("web-1", web_values, ipv4: "10.28.16.6") }
  let!(:small) { InstanceType.create!(name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 20) }
  let!(:medium) { InstanceType.create!(name: "Medium", vcpus: 2, memory_gb: 4, disk_gb: 40) }
  let!(:large) { InstanceType.create!(name: "Large", vcpus: 4, memory_gb: 8, disk_gb: 40) }

  def page = Nokogiri::HTML(response.body)

  def dialog = page.at_css("main dialog.svc-dialog")

  def text(css) = page.at_css(css)&.text&.squish

  def settings(instance = db, **params) = get(instance_path(instance, tab: "settings", **params))

  # What Size, Image and Tenant show in place of their buttons.
  def others = page.css("#resize_blocked, #rebuild_blocked, #move_blocked").map(&:text)

  def lines(css) = page.css("#{css} li").map { _1.text.squish }

  def dump(name)
    return unless ENV["SETTINGS_DUMPS"]

    FileUtils.mkdir_p(ENV["SETTINGS_DUMPS"])
    File.write(File.join(ENV["SETTINGS_DUMPS"], "#{name}.html"), response.body)
  end

  # No line or dialog names a mechanism (screen principles; owner, 2026-12-21), but the closed Details.
  after do
    shown = response&.media_type == "text/html" ? page.tap { |shown| shown.css("#instance_details").remove }.css(".settings, dialog.svc-dialog").map(&:text).join(" ") : ""
    expect(shown).not_to match(/pull request|\bplan\b|\bapply\b|\bapplied\b|\bADR\b|\.tf\b|tf-config|worker/i)
  end

  def instance!(name, values, tenant: "fleet", disk_count: 1, **attributes)
    ChangeRequest.create!(root: tenant, title: "Request #{name}", state: "applied", files: [ { "write" => values } ], merge_sha: "c" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator))
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on", guest_id: "debian11_64Guest", os: "Debian 13",
                     dns_name: "#{name}.example.com", network: "tenant", ovf_path: image, disk_count:, observed_at: Time.current, **attributes)
  end

  def services!(name, services)
    InstanceService.create!(tenant: "fleet", name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)
  end

  def merged!(kind, files, title: kind.capitalize)
    ChangeRequest.create!(root: "network", title:, kind:, state: "applied", merge_sha: "d" * 40, merged_at: 1.hour.ago, files:, **ChangeRequest.requested_by(operator))
  end

  def egress(id, name, port, protocol = "TCP") = { "id" => id, "alias" => name, "ports" => port, "protocol" => protocol }

  def access!(name, egress:, grants: [], exposures: {})
    merged!("access", [ { "access" => { "name" => name, "state" => { "network" => "tenant", "tenant" => "fleet", "host" => "#{name}.example.com", "exposures" => exposures, "grants" => grants, "egress" => egress } } } ])
  end

  before do
    vm_access!
    HostCapacity.create!(vcpus: 32, memory_gb: 64, disk_gb: 1000, set_by_label: "owner@example.com")
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    run = Run.create!(job_type: "image_build", state: "succeeded", parameters: { "family" => "debian13" }, **Run.starter_columns(operator))
    %w[debian13-2026-w47 debian13-2026-w51].each_with_index do |version, i|
      Image.create!(family: "debian13", version:, state: "built", build_run: run, built_at: 1.week.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                    ova_path: "/rails/storage/images/#{version}/#{version}.ova", promoted_at: (2 - i).days.ago)
    end
    services!("db-1", { "postgres" => { "data_volume" => "data" }, "docker" => { "data_root_volume" => "data" },
                        "backup_agent" => { "method" => "pg_dump", "databases" => [ "app" ], "interval" => "weekly", "at" => "03:00" } })
  end

  describe "the tab" do
    before do
      new_tenant!("shop", root_written: true, interface_identifier: "opt9")
      Integration.transaction { Integration.for("vsphere").change!(settings: { server: "esxi.lan", user: "svc-console" }, secret: "vsphere-#{'p' * 20}", actor: operator) }
    end

    it "has one row per setting, in order, each opening its dialog, and no Resize in the header" do
      settings
      dump("tab")
      expect(page.css(".settings > .card").map { |card| card.css("h3").map(&:text) }).to eq([ %w[Name Size Tenant], [ "Reboot", "System", "Image", "Deploy key" ], [ "Retire instance" ], [] ])
      expect(page.css(".settings h3").map { _1["id"] }).to eq(%w[rename_heading resize_heading move_heading reboot_heading system_heading rebuild_heading deploy_key_heading retire_heading])
      expect(page.at_css(".settings > .gone").css(".setting").map { _1["id"] }).to eq(%w[retire]) # apart from the rest
      expect(text("#resize .setting-state")).to eq("2 vCPU · 4 GB")
      expect(text("#move .setting-state")).to eq("fleet")
      expect(text("#retire")).to eq("Retire instance Removes db-1 and its system disk Retire")
      expect(page.css(".settings a.setting-act, .settings .dk-acts a").map { [ _1.text, _1["href"] ] })
        .to eq([ [ "Rename", "rename" ], [ "Resize", "resize" ], [ "Reboot", "reboot" ], [ "Choose", "system" ], [ "Rebuild", "rebuild" ], [ "Make and download", "deploy_key" ], [ "Retire", "retire" ] ].map { |label, name| [ label, instance_path(db, tab: "settings", dialog: name) ] })
      expect(text("#move_blocked")).to eq("Can't move with volumes") # owner, 2026-12-21
      expect(page.at_css("#move_blocked a")["href"]).to eq(instance_path(db, tab: "disks"))
      expect(page.css(".setting-foot").map { _1.text.squish }).to eq([ "Volumes and data are kept. Backed up first." ])
      expect(dialog).to be_nil
      expect(page.css("a").select { _1.text == "Resize" }.size).to eq(1)
      Integration.for("vm_access").destroy!
      settings
      expect([ text("#rename_blocked"), text("#rebuild_blocked") ]).to eq([ "Set up Instance access first", "Set up Instance access first" ])
    end

    it "says a protected instance can't be rebuilt or retired, and still resizes it" do
      db.update!(protected: true)
      settings
      dump("protected")
      expect(text("#rebuild_blocked")).to eq("Protected: can't be rebuilt")
      expect(text("#retire_blocked")).to eq("Protected: can't be retired")
      expect(page.at_css("#resize_open")).to be_present
      expect(page.at_css("#retire_open")).to be_nil
      settings(dialog: "retire")
      expect(dialog).to be_nil
    end

    it "keeps the other settings waiting for the one under way, but for one that never can" do
      change = ResizeRequest.new(instance: db, size: large.id.to_s).submit!(actor: operator)
      settings
      expect(text("#resize_state")).to eq("Resizing… getting ready Details")
      expect(page.css("#resize_open, #resize_blocked")).to be_empty
      expect(page.css("#rebuild_blocked, #move_blocked, #retire_blocked").map(&:text)).to eq([ "After the resize" ] * 3)
      expect(page.css("turbo-cable-stream-source").size).to eq(3) # its line follows its runs and its steps
      %w[resize move retire rebuild].each do |name|
        settings(dialog: name)
        expect(dialog).to be_nil
      end
      change.update_columns(state: "waiting_for_approval")
      settings
      dump("resize-approval")
      expect(text("#resize_state")).to eq("Resize is ready for your approval Review")
      expect(page.at_css("#resize_state a")["href"]).to eq(change_request_path(change))
      change.update_columns(state: "applying", approved_plan_hash: "f" * 64)
      db.update!(protected: true, power_state: "off") # as a change that restarts it leaves it meanwhile
      settings
      dump("resizing")
      expect(text("#resize_state")).to eq("Resizing… Details")
      expect(text("#retire_blocked")).to eq("Protected: can't be retired")
      expect(text("#move_blocked")).to eq("After the resize") # never "start it first"
      change.update_columns(state: "applied")
      settings
      expect(page.at_css("#resize_state")).to be_nil
      expect(page.at_css("#resize_open")).to be_present
    end

    it "shows a retire under way, and where a failed one left the instance" do
      change = RetireRequest.new(instance: db).submit!(actor: operator)
      change.update_columns(state: "applying", approved_plan_hash: "f" * 64)
      settings
      dump("retiring")
      expect(text("#retire_state")).to eq("Retiring… Details")
      expect(page.css("#resize_blocked, #rebuild_blocked, #move_blocked").map(&:text)).to eq([ "After the retire" ] * 3)
      change.update_columns(state: "failed", failure: "terraform exited with status 1")
      settings
      expect(text("#retire_state")).to eq("The retire failed. db-1 was not changed. Details Retry")
      expect(page.at_css("#retire_open")["href"]).to eq(instance_path(db, tab: "settings", dialog: "retire"))
      lost = Run.create!(job_type: "propose", state: "failed", failure_reason: "not_queued", root: change.root, parameters: { "root" => change.root, "change_request" => change.id }, **Run.starter_columns(operator))
      settings
      expect(text("#retire_state")).to eq("The console lost track of the retire: it may be done already. Details Retry")
      lost.destroy!
      change.update_columns(merge_sha: "e" * 40, merged_at: Time.current)
      settings
      dump("retire-failed")
      expect(text("#retire_state")).to eq("The retire failed partway, and db-1 may be gone. Details")
      expect(page.css("#retire_open, #retire_blocked")).to be_empty
      expect(others).to eq([ "Finish the open change first" ] * 3)
      expect(page.css("#resize_blocked a, #rebuild_blocked a, #move_blocked a").map { _1["href"] }.uniq).to eq([ change_request_path(change) ])
      # The next plan reads main without its file.
      db.update!(in_git: false, observed_at: 1.minute.from_now)
      settings
      dump("retire-failed-planned")
      expect(text("#retire_state")).to eq("The retire failed partway, and db-1 may be gone. Details")
      expect(others).to eq([ "Already being removed" ] * 3)
      expect(page.at_css("#resize_blocked a")["href"]).to eq(change_request_path(change))
      post resize_instance_path(db), params: { resize_request: { size: large.id.to_s } }
      expect(dialog.at_css("[role=alert]").text.squish).to eq("Nothing was done. Already being removed.")
    end

    it "keeps saying it is being retired once the retire is merged, until a plan no longer finds it" do
      change = RetireRequest.new(instance: db).submit!(actor: operator)
      change.update_columns(state: "applying", approved_plan_hash: "f" * 64, merge_sha: "e" * 40, merged_at: Time.current)
      settings
      expect(ResizeRequest.new(instance: db).refusal).to start_with("Its file is hand-written") # the server's words, as before
      expect(text("#retire_state")).to eq("Retiring… Details")
      expect(others).to eq([ "After the retire" ] * 3)
      change.update_columns(state: "applied")
      settings
      expect(text("#retire_state")).to eq("Retiring… Details")
      db.update!(in_git: false, observed_at: 1.minute.from_now)
      settings
      expect(page.at_css("#retire_state")).to be_nil
      expect(page.css(".setting-why").map(&:text)).to eq([ "Already being removed" ] * 6)
      expect(page.css(".setting-why a")).to be_empty # it may be an earlier instance's retire
    end

    it "points at the change that failed and left it off, before anything else that stops a move" do
      change = ResizeRequest.new(instance: web, size: large.id.to_s).submit!(actor: operator)
      change.update_columns(state: "failed", merge_sha: "e" * 40, merged_at: Time.current)
      web.update!(power_state: "off")
      settings(web)
      expect(text("#move_blocked")).to eq("Finish the open change first")
      expect(page.at_css("#move_blocked a")["href"]).to eq(change_request_path(change))
      expect(MoveRequest.new(instance: web).refusal).to eq("web-1 is powered off: start it first, since the move waits for its new address.")
      change.update_columns(state: "applied")
      settings(web)
      expect(text("#move_blocked")).to eq("Powered off: start it first")
    end

    it "has Reboot, or why not, with the state it is in, and what it is made of in closed details" do
      settings
      expect(text("#reboot")).to eq("Reboot Running Reboot")
      expect(page.at_css("#restart_open")["href"]).to eq(instance_path(db, tab: "settings", dialog: "reboot"))
      details = page.at_css("details#instance_details")
      expect([ details["open"], details.css("dt").map(&:text), details.css("dd").map { _1.text.squish }.drop(1) ]).to eq([ nil, [ "Image", "vSphere guest ID", "File" ], %w[debian11_64Guest tf-config/tenants/fleet/instance_db-1.tf] ])
      expect(details.css("dd").first.text.squish).to eq("debian13-2026-w47 built 7 days ago")
      expect(details.at_css("dd a")["href"]).to eq(image_path(Image.find_by!(version: "debian13-2026-w47")))
      db.update!(ovf_path: Image.find_by!(version: "debian13-2026-w51").ova_path)
      settings
      expect(page.css("#instance_details dd").first.text.squish).to eq("debian13-2026-w51 built 7 days ago, the default")
      db.update!(power_state: "off", guest_id: nil, ovf_path: nil)
      settings
      expect(text("#reboot")).to eq("Reboot Stopped Powered off: can't reboot")
      expect(page.css("#instance_details dd").first.text.squish).to start_with("None recorded")
      db.update!(ovf_path: "/Users/me/debian.ova")
      settings
      expect(page.css("#instance_details dd").first.text.squish).to eq("/Users/me/debian.ova not a console build")
    end

    it "says an instance declared by hand without a file of its own is managed by hand" do
      web.update!(address: 'module.nodes["web-1"]')
      settings(web)
      expect(page.css(".setting-why").map(&:text)).to eq(%w[renamed resized moved rebuilt retired].map { "Managed by hand: can't be #{_1} here" })
    end

    it "asks again for the size a failed resize wanted, and goes on at its change once it is merged" do
      change = ResizeRequest.new(instance: db, size: large.id.to_s).submit!(actor: operator)
      change.update_columns(state: "failed", failure: "terraform exited with status 1")
      settings
      dump("resize-failed")
      expect(text("#resize_state")).to eq("The resize failed. db-1 was not changed. Details Retry")
      get page.at_css("#resize_open")["href"]
      expect(dialog.at_css("input[checked]")["value"]).to eq(large.id.to_s)
      change.update_columns(merge_sha: "e" * 40, merged_at: Time.current)
      settings
      expect(text("#resize_state")).to eq("The resize failed, and db-1 may be off. Details")
      expect(page.css("#resize_open, #resize_blocked")).to be_empty
    end

    it "shows nothing of an instance whose file isn't known, or of an earlier one's changes" do
      earlier = ChangeRequest.create!(root: "fleet", title: "Retire web-1", kind: "retire", state: "failed", files: [ { "delete" => web.instance_file } ], **ChangeRequest.requested_by(operator))
      earlier.update_columns(id: ChangeRequest.minimum(:id) - 1)
      settings(web)
      expect(page.at_css("#retire_state")).to be_nil
      web.update!(in_git: false)
      settings(web)
      expect(page.css(".setting-foot.bad, .setting-foot.now")).to be_empty
    end
  end

  describe "Resize" do
    def resize(instance = db, **form) = post(resize_instance_path(instance), params: { resize_request: form })

    it "offers the sizes, marking its own, and the custom fields, and says it restarts" do
      settings(dialog: "resize")
      dump("dialog-resize")
      expect(dialog.css("label.svc-opt").map { _1.text.squish }).to eq([ "Small 1 vCPU · 2 GB", "Medium 2 vCPU · 4 GB, now", "Large 4 vCPU · 8 GB", "Custom Choose vCPU and memory" ])
      expect(dialog.at_css("input[checked]")["value"]).to eq(medium.id.to_s)
      expect(text("#resize_restart")).to eq("db-1 turns off and on again to change size.")
      expect(dialog.css("#resize_past, #resize_protected, input[type=checkbox], [role=alert], input[disabled]")).to be_empty
      expect(dialog.at_css("form")["novalidate"]).to be_present # a hidden custom field never holds the form
      expect(dialog["data-drawer-close-url-value"]).to eq(instance_path(db, tab: "settings", anchor: "resize_heading"))
      db.update!(power_state: "off")
      settings(dialog: "resize")
      expect(text("#resize_restart")).to eq("db-1 is off. This turns it on, then off again.") # INSTANCE-POWER
    end

    it "only grows a protected instance, in the dialog and on the server" do
      db.update!(protected: true)
      settings(dialog: "resize")
      dump("dialog-resize-protected")
      expect(text("#resize_protected")).to eq("db-1 is protected, so it can only grow.")
      expect(dialog.css("input[disabled]").map { _1["value"] }).to eq([ small.id.to_s ])
      resize(size: small.id.to_s)
      expect(response).to have_http_status(:unprocessable_content)
      dump("dialog-resize-shrink")
      expect(page.css("#resize_problems p").map(&:text)).to eq([ "vCPU can't shrink: db-1 is protected", "Memory can't shrink: db-1 is protected" ])
      expect(dialog.at_css("input[checked]")["value"]).to eq(medium.id.to_s) # the size it has
      expect(dialog.css("#resize_request_vcpus_error, [aria-invalid]")).to be_empty # the custom fields don't show
      medium.destroy!
      resize(size: small.id.to_s)
      expect(dialog.at_css("input[checked]")["value"]).to eq(SizeFields::CUSTOM)
      resize(size: SizeFields::CUSTOM, vcpus: "2", memory_gb: "2")
      expect(page.at_css("#resize_problems")).to be_nil
      expect(page.at_css("[autofocus]")["id"]).to eq("resize_request_memory_gb")
    end

    it "says a protected instance's size isn't known yet, whatever size is posted" do
      db.update!(protected: true, num_cpus: nil, memory_mb: nil)
      resize(size: small.id.to_s)
      expect(response).to have_http_status(:unprocessable_content)
      expect(dialog.at_css("[role=alert]").text.squish).to eq("Nothing was done. Refresh first: its size isn't known yet.")
    end

    it "checks the capacity when it is posted: past 80% it asks, and over the host it refuses" do
      HostCapacity.current.update!(vcpus: 16, memory_gb: 14)
      resize(size: large.id.to_s)
      dump("dialog-resize-past")
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#resize_past")).to eq("The host would use 12 of 14 GB memory.")
      expect(dialog.at_css("input[type=checkbox]")["aria-describedby"]).to eq("resize_past")
      expect(ChangeRequest.where(kind: "resize")).to be_empty
      resize(size: SizeFields::CUSTOM, vcpus: "3", memory_gb: "16")
      dump("dialog-resize-over")
      expect(dialog.at_css("[role=alert]").text).to include("Memory would need 20 GB: 8 reserved + 12 requested, over the host's 14 GB by 6 GB.")
      expect(dialog.at_css("input[checked]")["value"]).to eq(SizeFields::CUSTOM)
      resize(size: "")
      expect(dialog.at_css("[role=alert]").text.squish).to eq("Size is required")
      resize(size: large.id.to_s, accept_warning: "1")
      expect(response).to redirect_to(change_request_path(ChangeRequest.find_by!(kind: "resize")))
    end
  end

  describe "Move" do
    let!(:shop) { new_tenant!("shop", posture: "protected", root_written: true, interface_identifier: "opt9") }

    it "says every access change it makes, each only when it applies" do
      new_tenant!("ci", posture: "private", root_written: true, interface_identifier: "opt10")
      services!("web-1", { "docker" => {}, "backup_agent" => { "method" => "pg_dump", "databases" => [ "app" ], "interval" => "weekly", "at" => "03:00" } })
      db.update!(tenant: "legacy/platform", network: "public") # not a neighbour
      settings(web)
      dump("tab-web")
      settings(web, dialog: "move", move_target: "shop")
      dump("dialog-move")
      expect(lines("#move_kept")).to eq([ "Name and DNS", "Disk, services and backups" ])
      expect(lines("#move_access")).to eq([ "shop has no web access out until you add a rule." ])
      expect(text("#move_waits")).to eq("Other changes in fleet and shop, and access changes in every tenant, wait until the move is done.")

      %w[cache-1 api-1].each { instance!(_1, base.merge("name" => _1)) }
      instance!("pay-1", base.merge("name" => "pay-1"), tenant: "shop")
      access!("web-1", egress: [ egress("e000001", "github_web", "443"), egress("e000002", "dns_out", "53", "UDP") ], exposures: { "web" => { "ports" => [ "443" ], "protocol" => "TCP" } },
                       grants: [ { "id" => "g000001", "exposure" => "web", "from" => "tenant", "source" => "fleet" } ])
      access!("cache-1", egress: [], exposures: { "redis" => { "ports" => [ "6379" ], "protocol" => "TCP" } }, grants: [ { "id" => "g000002", "exposure" => "redis", "from" => "tenant", "source" => "fleet" } ])
      settings(web, dialog: "move", move_target: "shop")
      dump("dialog-move-access")
      expect(lines("#move_access")).to eq([ "Every instance in shop can reach github_web on 443 and dns_out on 53/udp, as web-1 does now.", "fleet can no longer reach github_web on 443 and dns_out on 53/udp.",
                                            "web-1 and each of api-1 and cache-1 need a rule to reach each other.", "shop has no web access out until you add a rule.",
                                            "Rules that let fleet reach cache-1 no longer cover web-1.", "Rules for web-1 can take up to 10 minutes to follow its new address." ])
    end

    it "shows the move under way, waiting for approval" do
      change = MoveRequest.new(instance: web, target: "shop").submit!(actor: operator)
      change.update_columns(state: "waiting_for_approval")
      settings(web)
      expect(text("#move_state")).to eq("Move is ready for your approval Review")
      change.update_columns(state: "applying", approved_plan_hash: "f" * 64)
      settings(web)
      dump("moving")
      expect(text("#move_state")).to eq("Moving to shop… Details")
      expect(page.css("#resize_blocked, #rebuild_blocked, #retire_blocked").map(&:text)).to eq([ "After the move" ] * 3)
    end

    it "shows another change made at the same moment as its refusal" do
      allow(ChangeRequest).to receive(:propose!).and_raise(ActiveRecord::RecordNotUnique)
      post move_instance_path(web), params: { move_target: "shop", confirm_name: "web-1" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(dialog.at_css("[role=alert]").text.squish).to eq("Another change for this instance was opened just now: open it from Activity, or try again.")
      post retire_instance_path(web), params: { confirm_name: "web-1" }
      expect(dialog.at_css("[role=alert]").text).to include("Another change for this instance was opened just now")
    end
  end

  describe "Retire" do
    it "says what is kept, and takes the name typed" do
      settings(dialog: "retire")
      dump("dialog-retire")
      expect(dialog.at_css("h2").text).to eq("Retire db-1?")
      expect(dialog.text.squish).to include("Removes db-1 and its system disk. This can't be undone.")
      expect(lines("#retire_kept")).to eq([ "Volumes: data, logs (on Disks)", "Backups, until they expire" ])
      expect(dialog.css("#retire_removed, #retire_fleet")).to be_empty
      expect(dialog.at_css("form")["data-confirm-name-expected-value"]).to eq("db-1")
      post retire_instance_path(db), params: { confirm_name: "db" }
      dump("dialog-retire-wrong")
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#retire_confirm_name_error")).to eq("Nothing was done: type db-1 exactly to confirm.")
      expect(page.at_css("#retire_confirm_name")["autofocus"]).to be_present
      expect(ChangeRequest.where(kind: "retire")).to be_empty
    end

    it "says what else goes: the tunnel's hostnames, rules, the tenant's access out, and a host in Fleet Security" do
      fleet_cmdb_dashboard!
      settings(web, dialog: "retire")
      expect(text("#retire_fleet")).to start_with("If web-1 is listed in Fleet Security, retire it there")
      expect(dialog.at_css("#retire_kept")).to be_nil
      services = services!("web-1", { "fleet_agent" => {}, "cloudflare_tunnel" => { "routes" => [ { "hostname" => "app.example.com" } ] } })
      access!("web-1", egress: [ egress("e000001", "smtp_relay", "587") ])
      declared = %w[web-1 db-1].to_h { [ _1, { "host" => "#{_1}.example.com", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } ] }
      targets = %w[web-1 db-1 web-1].each_with_index.map { |vm, n| { "id" => "t00000#{n}", "vm" => vm, "port" => "https" } }
      tenant_file!("fleet", { "vms" => declared, "rules" => [ { "id" => "r000001", "from" => "tenant", "source" => "shop", "targets" => targets.last(1) },
                                                              { "id" => "r000002", "from" => "tenant", "source" => "ci", "targets" => targets.first(2) } ] })
      settings(web, dialog: "retire")
      dump("dialog-retire-more")
      expect(lines("#retire_removed")).to eq([ "Its Cloudflare Tunnel: app.example.com stops working", "fleet's rule for tenant shop, left with no instance", "Its place in fleet's rule for tenant ci",
                                               "fleet's access out to smtp_relay on 587, for every instance in it; add it to another one afterwards" ])
      expect(text("#retire_fleet")).to start_with("web-1 stays listed in Fleet Security: retire it there")
      services.update!(services: { "fleet_agent" => {}, "cloudflare_tunnel" => { "routes" => [ { "hostname" => "b.example.com" }, { "hostname" => "a.example.com" } ] } })
      web.update!(fleet_host_id: 7) # the console enrolled it, so the console retires it
      settings(web, dialog: "retire")
      expect(lines("#retire_removed")).to include("Its Cloudflare Tunnel: a.example.com and b.example.com stop working", "Its host in Fleet Security")
      expect(dialog.at_css("#retire_fleet")).to be_nil
    end

    it "says that Cloudflare Access goes too, with the hostnames that lose their sign-in" do
      state_bucket!(actor: operator)
      allow_any_instance_of(AccessControl).to receive(:main).and_return([ { "hostname" => "app.example.com", "allow" => "team", "session" => "24h", "bypass" => [] } ])
      settings(web, dialog: "retire")
      dump("dialog-retire-access")
      expect(lines("#retire_removed")).to eq([ "Its Cloudflare Access: the sign-in for app.example.com" ])
      allow_any_instance_of(AccessControl).to receive(:main).and_return([])
      settings(web, dialog: "retire")
      expect(lines("#retire_removed")).to eq([ "Its Cloudflare Access" ])
    end

    it "gives every refusal a short reason, linked to where it is dealt with" do
      web # with nothing else on it
      reason = lambda do
        settings(web)
        [ text("#retire_blocked"), page.at_css("#retire_blocked a")&.[]("href") ]
      end
      web.update!(disk_count: 2)
      expect(reason.()).to eq([ "Has disks the console doesn't manage", instance_path(web, tab: "disks") ])
      web.update!(disk_count: 1)
      change = db_change = ChangeRequest.create!(root: "network", title: "web-1's access", kind: "access", files: [ { "delete" => Generated::AccessFile.path_for("web-1") } ], **ChangeRequest.requested_by(operator))
      expect(reason.()).to eq([ "Finish the open change first", change_request_path(change) ])
      db_change.update!(state: "rejected")
      allow(ChangeRequest).to receive(:untidy_move_of).and_return(change)
      expect(reason.()).to eq([ "Finish its move first", change_request_path(change) ])
      allow(ChangeRequest).to receive_messages(untidy_move_of: nil, hold_refusal: "Tenant fleet is held by move #7 (api-1): resume or finish it first.")
      allow(RootHold).to receive(:on).and_return(instance_double(RootHold, change_request: change))
      expect(reason.()).to eq([ "Finish the move under way first", change_request_path(change) ])
      allow(ChangeRequest).to receive(:hold_refusal).and_return(nil)
      allow_any_instance_of(AccessControl).to receive(:retire_files).and_return([ {}, {} ])
      expect(reason.()).to eq([ "Set up the State bucket first", integrations_path ])
    end
  end

  it "links a move's reasons to Cloudflare Tunnel and Cloudflare Access" do
    new_tenant!("shop", root_written: true)
    service = services!("web-1", { "cloudflare_tunnel" => {} })
    settings(web)
    dump("move-tunnel")
    expect(text("#move_blocked")).to eq("Remove Cloudflare Tunnel first")
    expect(page.at_css("#move_blocked a")["href"]).to eq(instance_path(web, tab: "cloudflare_tunnel"))
    service.destroy!
    allow_any_instance_of(AccessControl).to receive(:installed?).and_return(true)
    settings(web)
    expect(text("#move_blocked")).to eq("Remove Cloudflare Access first")
    expect(page.at_css("#move_blocked a")["href"]).to eq(instance_path(web, tab: "cloudflare_access"))
  end
end

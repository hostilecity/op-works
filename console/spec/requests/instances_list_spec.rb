require "rails_helper"

# The Instances list (NEW-LOOK, FR-1.2, FR-1.3; mockup instances-v3.html): a row's parts, its one status in order of what
# presses most, the filters as query parameters, the heads that sort, and the row's menu.
#
# INSTANCES_DUMPS=<folder> saves pages as they render, for the pull request's screenshots.
RSpec.describe "Instances list", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def dump(name) = ENV["INSTANCES_DUMPS"] && File.write(File.join(ENV["INSTANCES_DUMPS"], "#{name}.html"), response.body)

  def text(css) = page.at_css(css)&.text&.squish

  def item(name) = page.css(".tl .tn").find { _1.at_css(".hit")["aria-label"] == "Open #{name}" }

  def names = page.css(".tl .tn .hit").map { _1["aria-label"].delete_prefix("Open ") }

  # [its kind, its words, where it leads] for each row, by name.
  def status(name) = item(name).at_css(".stt").then { [ _1["class"].delete_prefix("stt "), _1.text.squish, _1["href"] ] }

  def segments = page.css(".segs a").map { [ _1.text.squish, _1["aria-current"] ] }

  let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", **Run.starter_columns(Audit::SYSTEM)) }

  def instance(name, tenant: "legacy/fleet", **attributes)
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40,
                     ipv4: "192.0.2.#{Instance.count + 10}", dns_name: "#{name}-vm.example.net", family: "debian13", observed_at: 1.hour.ago, **attributes)
  end

  def filled(name, percent, tenant: "legacy/fleet") = SizeSample.create!(tenant:, name:, kind: "filesystem", subject: "/", bytes: 40.gigabytes * percent / 100, capacity: 40.gigabytes, taken_at: 1.hour.ago)

  # An instance with a failed services check, a waiting backup and a disk at 85%, read from three tables.
  def troubled(name, tenant: "legacy/fleet", **attributes)
    instance(name, tenant:, **attributes).tap do
      InstanceService.create!(tenant:, name:, state: "generated", services: { "docker" => {}, "backup_agent" => { "databases" => [ "app" ] } }, commit_sha: "a" * 40, synced_at: Time.current)
      ServiceCheck.create!(tenant:, name:, run:, state: "failed", checked_at: 2.hours.ago)
      ServiceCheck.create!(tenant:, name:, run:, state: "in_sync", checked_at: 3.hours.ago)
      BackupCheck.create!(tenant:, name:, kind: "status", state: "waiting", summary: "No backup yet.", checked_at: 1.hour.ago)
      filled(name, 85, tenant:)
    end
  end

  # services: whether it is of its services file, as only one of each file may be open.
  def change!(name, state: "waiting_for_approval", kind: "resize", root: "legacy/fleet", services: false, **attributes)
    attributes = { approved_plan_hash: "d" * 64, **attributes } if state == "applying"
    ChangeRequest.new(root:, title: "Resize #{name}", kind:, state:, files: [ { "write" => { "name" => name } } ], **ChangeRequest.requested_by(operator), **attributes).tap do |change|
      change.valid?
      change.target_path = Generated::Writer.path_for(root, name).then { services ? _1.sub(/\.tf\z/, ".services.yml") : _1 }
      change.save!(validate: false)
    end
  end

  def image!(name, built_at)
    build = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "succeeded", **Run.starter_columns(Audit::SYSTEM))
    Image.create!(family: "debian13", version: name, state: "built", build_run: build, built_at:, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64, ova_path: "/rails/storage/images/#{name}.ova").ova_path
  end

  # UX-CONSISTENCY: which run an older image, counted on Images and filtered here, in the words of each one's own page.
  it "says and filters which run an older image than new instances of their system use" do
    old, current = image!("debian13-2026-w40", 11.weeks.ago), image!("debian13-2026-w51", 1.day.ago)
    instance("db-1", ovf_path: old)
    instance("web-1", ovf_path: current)
    instance("by-hand")
    get instances_path
    expect(page.at_css("#older_image")).to be_nil # nothing to update to yet
    expect(item("db-1").text.squish).to include("11 weeks old")

    Image.find_by!(ova_path: current).update!(promoted_at: Time.current)
    get instances_path
    expect(text("#older_image")).to eq("Update available1")
    expect(item("db-1").text.squish).to include("Debian 13 Update available")
    expect(item("web-1").text).to include("This week's image")
    get page.at_css("#older_image")["href"]
    expect(names).to eq([ "db-1" ])
    expect([ page.at_css("#older_image")["aria-current"], page.at_css(".tools .clear")["href"] ]).to eq([ "true", instances_path ])
    expect(page.at_css(".tools input[name=image]")["value"]).to eq("older") # a search keeps it

    get images_path
    expect(page.at_css("section[aria-labelledby=family_debian13] a[href*='image=older']")).to have_attributes(text: "1 on an older image")
      .and(satisfy { _1["href"] == instances_path(os: "debian13", image: "older") })
    get instances_path(os: "debian13", image: "older")
    expect(names).to eq([ "db-1" ])
    Instance.find_by!(name: "db-1").update!(ovf_path: current)
    get instances_path(image: "older")
    expect([ text("#no_match strong"), text("#older_image") ]).to eq([ "Nothing matches", "Update available0" ])
    get images_path
    expect(page.css("a[href*='image=older']")).to be_empty
  end

  # As its Settings tab: by the family its image or guest ID names, and by when both were built. Where either date is missing,
  # any image but the current one counts as older.
  it "calls an image older than the current one unless it was built later or its system isn't known" do
    older, newer = image!("debian13-2026-w50", 9.days.ago), image!("debian13-2026-w51", 2.days.ago)
    instance("web-1", ovf_path: newer)
    instance("by-hand", ovf_path: "/images/mine.ova", guest_id: nil)
    Image.find_by!(ova_path: newer).update!(promoted_at: 1.day.ago)
    Image.find_by!(ova_path: older).update!(promoted_at: Time.current)
    get instances_path
    expect(page.at_css("#older_image")).to be_nil
    expect(item("web-1").text + item("by-hand").text).not_to include("Update available")
    get images_path
    expect(page.css("a[href*='image=older']")).to be_empty
    get instance_path(Instance.find_by!(name: "web-1"), tab: "settings")
    expect(text("#rebuild_image_state")).to eq("Up to date")
    get instance_path(Instance.find_by!(name: "by-hand"), tab: "settings")
    expect(page.at_css("#rebuild_image_state")).to be_nil

    Instance.find_by!(name: "by-hand").update!(guest_id: ImageFamilies.fetch("debian13").guest_id) # its system is known now, its image's date isn't
    get instances_path
    expect([ text("#older_image"), item("by-hand").text.squish ]).to match([ "Update available1", include("Update available") ])
    get instance_path(Instance.find_by!(name: "by-hand"), tab: "settings")
    expect(text("#rebuild_image_state")).to eq("Update available")
  end

  it "is as drawn: what each instance is, its size, its address, its system and one status, the most pressing first" do
    Tenant.where(legacy: true).delete_all
    %w[shop analytics media identity payments].each_with_index { |name, i| new_tenant!(name, posture: "public", vlan_id: 2801 + i, subnet: "10.28.192.#{i * 16}/28", root_written: true, interface_identifier: "opt#{i + 1}") }
    fresh, older = image!("debian13-2026-w52", 2.days.ago), image!("debian13-2026-w49", 3.weeks.ago)
    db = instance("stats-db", tenant: "analytics", num_cpus: 2, memory_mb: 8192, disk_gb: 160, ipv4: "10.28.192.19", ovf_path: fresh)
    InstanceService.create!(tenant: "analytics", name: "stats-db", state: "generated", services: { "postgres" => {}, "backup_agent" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
    BackupCheck.create!(tenant: "analytics", name: "stats-db", kind: "status", state: "failed", checked_at: 8.hours.ago)
    instance("runner-1", tenant: "identity", ovf_path: fresh)
    (0..10).each { |day| SizeSample.create!(tenant: "identity", name: "runner-1", kind: "filesystem", subject: "/", bytes: 40.gigabytes * (84 + day) / 100, capacity: 40.gigabytes, taken_at: (10 - day).days.ago - 1.hour) }
    instance("db-1", tenant: "shop", num_cpus: 4, memory_mb: 8192, disk_gb: 120, ovf_path: fresh)
    resize = change!("db-1", root: "shop")
    instance("cdn-1", tenant: "media", power_state: nil, in_state: false, ipv4: nil, ovf_path: fresh, observed_at: nil)
    creating = change!("cdn-1", root: "media", kind: "request", state: "applying", merge_sha: "b" * 40)
    instance("stats-1", tenant: "analytics", num_cpus: 4, disk_gb: 80, power_state: "off", ovf_path: older)
    instance("ledger-db", tenant: "payments", num_cpus: 4, memory_mb: 16_384, disk_gb: 200, ovf_path: older, protected: true)
    instance("web-1", tenant: "shop", ovf_path: fresh)

    get instances_path
    dump("list")
    expect([ text("h1"), text("#instances_total"), page.at_css("title").text ]).to eq([ "Instances", "7 instances in 5 tenants", "Instances · Homelab Cloud" ])
    expect(names).to eq(%w[runner-1 stats-db db-1 cdn-1 stats-1 ledger-db web-1])
    expect(names.map { status(_1).first(2) }).to eq([ [ "bad", "Almost out of disk 94% used" ], [ "bad", "Backup check failed Checked about 8 hours ago" ], [ "wait", "Approve a change Resize db-1" ],
                                                      [ "run", "Being created" ], %w[off Off], %w[ok Healthy], %w[ok Healthy] ])
    expect(names.map { status(_1).last }).to eq([ instance_path(Instance.find_by!(name: "runner-1"), tab: "disks"), instance_path(db, tab: "postgres", anchor: "backups"), change_request_path(resize), change_request_path(creating), nil, nil, nil ])
    expect(page.css(".tl .ico")).to be_empty # the owner's choice, 2026-12-26
    expect(item("stats-db").css(".who small, .u b, .ce").map { _1.text.squish }).to eq([ "analytics", "2", "8 GB", "160 GB", "10.28.192.19", "System: Debian 13 This week's image" ])
    expect(item("stats-1").css(".ce").last.text.squish).to eq("System: Debian 13 3 weeks old")
    expect(item("cdn-1").at_css(".ce.mono").text).to eq("—")
    expect(item("stats-db").at_css(".ce.mono")["title"]).to eq("stats-db-vm.example.net")
    expect(item("ledger-db").at_css("strong").text.squish).to eq("ledger-db Protected: can't be retired or shrunk")
    expect(segments).to eq([ [ "All7", "true" ], [ "Running5", nil ], [ "Off1", nil ] ])
    expect(text("#needs_attention")).to eq("Needs attention3")
    expect(page.at_css("main").text).not_to match(/Terraform|vSphere|git|Not installed/) # its words are about instances
  end

  it "has the one status that presses most, in the words of the bell, and says how much more is wrong" do
    vm = troubled("zulu")
    get instances_path
    expect(status("zulu")).to eq([ "bad", "Services couldn't be checked Checked about 2 hours ago; 2 more", instance_path(vm, tab: "services") ])
    ServiceCheck.where(name: "zulu", state: "failed").update_all(state: "drifted", changed_tasks: 3)
    get instances_path
    expect(status("zulu").first(2)).to eq([ "warn", "Services out of step 3 tasks would change; 2 more" ])
    ServiceCheck.delete_all
    get instances_path
    expect(status("zulu")).to eq([ "warn", "Backup waiting Checked about 1 hour ago; 1 more", instance_path(vm, tab: "postgres", anchor: "backups") ])
    BackupCheck.delete_all
    get instances_path
    expect(status("zulu")).to eq([ "warn", "Disk filling up 85% used", instance_path(vm, tab: "disks") ])
    InstanceService.for(vm).update!(state: "edited")
    SizeSample.delete_all
    get instances_path
    expect(status("zulu")).to eq([ "warn", "Services edited by hand", instance_path(vm, tab: "services") ])

    # A change that waits comes before a warning, and one that didn't finish before everything.
    waiting = change!("zulu")
    get instances_path
    expect(status("zulu")).to eq([ "wait", "Approve a change Resize zulu", change_request_path(waiting) ])
    stopped = change!("zulu", services: true, state: "failed", merge_sha: "b" * 40, failure: "It stopped.")
    get instances_path
    expect(status("zulu")).to eq([ "bad", "Change didn't finish #{ChangeTitle.new(stopped).now}", change_request_path(stopped) ])
    waiting.update_columns(state: "failed", merge_sha: "b" * 40, failure: "It stopped.")
    get instances_path
    expect(status("zulu")).to eq([ "bad", "2 changes didn't finish #{ChangeTitle.new(waiting).now} and 1 more", activity_path(tenant: "legacy/fleet", instance: "legacy/fleet/zulu") ])
  end

  it "says that it is suspended, or in a state nobody knows, before a warning, and counts the rest, whether it is off too" do
    { "paused" => "suspended", "lost" => nil, "dark" => "off" }.each { |name, power_state| instance(name, power_state:).then { filled(name, 85) } }
    get instances_path
    expect(%w[paused lost dark].map { status(_1).first(2) }).to eq([ [ "warn", "Suspended 1 more" ], [ "warn", "State not known 1 more" ], [ "warn", "Disk filling up 85% used; off" ] ])
    troubled("zulu", power_state: "suspended")
    get instances_path
    expect(status("zulu").first(2)).to eq([ "bad", "Services couldn't be checked Checked about 2 hours ago; 3 more" ]) # a failure first; suspended, its backup and its disk are the rest
  end

  it "says that it is suspended under a change to approve, and off under one no longer in git" do
    instance("paused", power_state: "suspended")
    change!("paused")
    instance("left", power_state: "off", in_git: false)
    get instances_path
    expect(status("paused").first(2)).to eq([ "wait", "Approve a change Resize paused; suspended" ])
    expect(status("left").first(2).last).to eq("No longer in git off")
  end

  describe "one that is off too, which its status alone doesn't say" do
    let!(:dark) { instance("dark", power_state: "off") }

    def said(name = "dark") = (get instances_path) && status(name).first(2)

    it "says so under a change that didn't finish" do
      change = change!("dark", state: "failed", merge_sha: "b" * 40, failure: "It stopped.")
      expect(said).to eq([ "bad", "Change didn't finish #{ChangeTitle.new(change).now}; off" ])
    end

    it "says so under a change to approve" do
      change!("dark")
      expect(said).to eq([ "wait", "Approve a change Resize dark; off" ])
      dump("off-too")
      expect(item("dark").at_css(".stt small").text).to eq("Resize dark; off")
    end

    it "says so under a change that is under way" do
      change = change!("dark", state: "applying", merge_sha: "b" * 40)
      expect(said).to eq([ "run", "Change under way #{ChangePage.new(change).title.doing}; off" ])
    end

    it "says so under an old reading" do
      dark.update!(observed_at: 9.days.ago)
      expect(said).to eq([ "warn", "Last read 9 days ago off" ])
    end

    it "says it once under what is wrong with it, and not under Off, or of one that runs or was never read" do
      filled("dark", 85)
      expect(said).to eq([ "warn", "Disk filling up 85% used; off" ])
      SizeSample.delete_all
      expect(said).to eq(%w[off Off])
      dark.update!(observed_at: nil)
      expect(said).to eq([ "idle", "Not read yet" ])
      instance("web-1")
      change!("web-1")
      expect(said("web-1")).to eq([ "wait", "Approve a change Resize web-1" ])
    end
  end

  it "says what is under way, and of the rest only what has been read" do
    instance("changing")
    change = change!("changing", state: "applying", merge_sha: "b" * 40)
    drifted = instance("drifted", drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ])
    instance("early", in_state: false, power_state: nil)
    instance("fresh", observed_at: nil, power_state: nil)
    instance("old", observed_at: 9.days.ago)
    instance("orphan", in_git: false)
    instance("paused", power_state: "suspended")
    instance("twin", tenant: "legacy/platform", power_state: "off")
    change!("twin") # of another tenant's instance with this name
    get instances_path
    dump("states")
    expect(status("changing")).to eq([ "run", "Change under way #{ChangePage.new(change).title.doing}", change_request_path(change) ])
    expect(status("drifted")).to eq([ "warn", "Changed outside the console 1 difference", instance_path(drifted, tab: "overview", anchor: "drift_heading") ])
    expect(%w[early fresh old orphan paused twin].map { status(_1).first(2) }).to eq([ [ "warn", "Not created yet" ], [ "idle", "Not read yet" ], [ "warn", "Last read 9 days ago" ], [ "warn", "No longer in git" ], [ "warn", "Suspended" ], %w[off Off] ])
    expect(names).to eq(%w[drifted early old orphan paused changing fresh twin])
    drifted.update!(drift: drifted.drift.map { _1.merge("kind" => "unapplied") }) # on main, not applied yet: nobody changed it
    get instances_path
    expect(status("drifted").second).to eq("Not as it should be 1 difference")
  end

  it "shows the fleet agent only when something is wrong with it" do
    { "good" => "online", "gone" => "offline", "late" => "stale" }.each_with_index do |(name, liveness), i|
      instance(name, fleet_host_id: i + 1, fleet_liveness: liveness, fleet_read_at: 1.hour.ago)
      InstanceService.create!(tenant: "legacy/fleet", name:, state: "generated", services: { "fleet_agent" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
    end
    get instances_path
    expect(%w[good gone late].map { status(_1).first(2) }).to eq([ %w[ok Healthy], [ "bad", "Fleet agent offline" ], [ "warn", "Fleet agent not reporting" ] ])
    expect(status("gone").last).to eq(instance_path(Instance.find_by!(name: "gone"), tab: "overview", anchor: "agent_heading"))
  end

  it "says when a size isn't known, in part or at all, and when a system isn't or is no longer supported" do
    instance("nodisk", disk_gb: nil, memory_mb: 1536)
    instance("unknown", num_cpus: nil, memory_mb: nil, disk_gb: nil, family: nil)
    get instances_path
    expect([ item("nodisk"), item("unknown") ].map { |row| row.css(".u b, .use .none").map(&:text) }).to eq([ [ "2", "1.5 GB", "—" ], [ "Not read yet" ] ])
    expect(item("unknown").css(".ce").last.text.squish).to eq("System: Unknown") # its label shows on a phone only
    allow(ImageFamilies).to receive(:[]).and_wrap_original { |original, key| original.call(key)&.with(support_ends: Date.yesterday) }
    get instances_path
    expect(item("nodisk").css(".ce").last.text.squish).to eq("System: Debian 13 Support ended")
  end

  it "reads the whole page in the same few queries, however many instances" do
    troubled("one")
    instance("two", ovf_path: "/rails/storage/images/x.ova")
    instance("calm") # asks for everything a status is made of
    change!("two")
    change!("one", state: "failed", merge_sha: "b" * 40, failure: "It stopped.")
    change!("two", services: true, state: "applying", merge_sha: "b" * 40)
    get instances_path
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/) }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get instances_path }
      queries
    end
    few = count.call
    troubled("three", tenant: "legacy/shadetree")
    troubled("four", tenant: "legacy/platform")
    instance("five", tenant: "legacy/homealert", ovf_path: "/rails/storage/images/y.ova")
    instance("six")
    %w[four six].zip(%w[legacy/platform legacy/fleet]) { |name, root| change!(name, root:) }
    change!("six", services: true, state: "failed", merge_sha: "b" * 40, failure: "It stopped.")
    change!("five", root: "legacy/homealert", state: "applying", merge_sha: "b" * 40)
    expect(count.call).to eq(few)
    expect(names.size).to eq(7)
  end

  it "finds by name, address or tenant, keeping the other filters, and counts each choice within them" do
    instance("web", power_state: "off")
    instance("db", tenant: "legacy/shadetree", dns_name: "data.example.net")
    troubled("cache", tenant: "legacy/shadetree")
    get instances_path(q: "SHADETREE")
    expect(names).to eq(%w[cache db])
    expect(segments).to eq([ [ "All2", "true" ], [ "Running2", nil ], [ "Off0", nil ] ])
    get instances_path(q: "data.example")
    expect(names).to eq(%w[db])
    get instances_path(q: "192.0.2.10")
    expect(names).to eq(%w[web])
    get instances_path(q: "nothing-like-it")
    expect(text("#no_match")).to eq("Nothing matchesShow all")
    expect(page.at_css("#instance_filter")["value"]).to eq("nothing-like-it")
    expect(page.css(".segs a").pluck("href")).to eq([ instances_path(q: "nothing-like-it"), instances_path(q: "nothing-like-it", power: "on"), instances_path(q: "nothing-like-it", power: "off") ])
  end

  it "shows only those running, off or needing attention, as addresses that can be linked, the bell's older one among them" do
    instance("web", power_state: "off")
    instance("calm")
    troubled("cache", tenant: "legacy/shadetree")
    get instances_path(show: "attention")
    expect(names).to eq(%w[cache]) # one that is off isn't in trouble for that
    expect([ page.at_css("#needs_attention")["aria-current"], page.at_css("#needs_attention")["href"] ]).to eq([ "true", instances_path ])
    get instances_path(power: "on", show: "attention")
    expect(page.css("#instance_filters input[type=hidden]").to_h { [ _1["name"], _1["value"] ] }).to eq("power" => "on", "show" => "attention")
    [ { power: "off" }, { show: "stopped" } ].each do |off|
      get instances_path(off)
      expect(names).to eq(%w[web])
      expect(segments.last).to eq([ "Off1", "true" ])
    end
    get instances_path(show: "bogus", power: "bogus")
    expect(names).to eq(%w[cache web calm])
  end

  it "filters by system, Unknown being an instance without a known family" do
    instance("deb")
    instance("ubu", family: "ubuntu2604")
    instance("old", family: nil)
    get instances_path(os: "ubuntu2604")
    expect(names).to eq(%w[ubu])
    expect(page.css("#instance_os option").map { [ _1.text, _1["value"], _1["selected"] ] })
      .to eq([ [ "Any system", "", nil ], [ "Debian 13", "debian13", nil ], [ "Ubuntu 26.04 LTS", "ubuntu2604", "selected" ], %w[Unknown unknown] + [ nil ] ])
    get instances_path(os: "unknown")
    expect(names).to eq(%w[old])
    get instances_path(os: "windows")
    expect(names.size).to eq(3)
  end

  it "keeps the chosen tenant in its filters and links, leads to its page, and offers a request only where one can be made" do
    instance("deb")
    instance("lb", tenant: "legacy/platform", power_state: "off")
    get instances_path(tenant: "legacy/platform", power: "off", sort: "size")
    expect(names).to eq(%w[lb])
    expect(page.css(".segs a").first["href"]).to eq(instances_path(tenant: "legacy/platform", sort: "size"))
    expect(page.css("#instance_filters input[type=hidden]").to_h { [ _1["name"], _1["value"] ] }).to eq("power" => "off", "sort" => "size")
    expect(page.css("select#instance_tenant option").map { [ _1.text, _1["value"] ] })
      .to eq([ [ "Any tenant", "" ], [ "fleet (Legacy)", "legacy/fleet" ], [ "homealert (Legacy)", "legacy/homealert" ], [ "platform (Legacy)", "legacy/platform" ],
               [ "shadetree (Legacy)", "legacy/shadetree" ] ])
    expect(page.at_css("select#instance_tenant option[selected]")["value"]).to eq("legacy/platform")
    expect([ text("#instances_total"), page.at_css("#instances_total a")["href"] ]).to eq([ "1 instance in platform (Legacy) Legacy", legacy_tenant_path("platform") ])
    expect(page.at_css("main a[href^='#{new_vm_request_path}']")).to be_nil # a legacy tenant takes no new instances
    expect(page.at_css("#instance_filters a.clear")["href"]).to eq(instances_path)
    new_tenant!("fleet")
    get instances_path
    expect(page.css("select#instance_tenant option").map(&:text).first(3)).to eq([ "Any tenant", "fleet", "fleet (Legacy)" ])
    expect(page.at_css("a.btn[href='#{new_vm_request_path}']").text).to eq("Request instance")
    expect(page.at_css("#instance_filters a.clear")).to be_nil
    get instances_path(tenant: "fleet")
    expect(page.at_css("a.btn[href='#{new_vm_request_path(tenant: 'fleet')}']").text).to eq("Request instance")
    expect(page.at_css("#no_match a")["href"]).to eq(instances_path) # nothing else narrows it
    get instances_path(tenant: "fleet", q: "nowhere")
    expect(page.at_css("#no_match a")["href"]).to eq(instances_path(tenant: "fleet"))
  end

  it "sorts by name, size or status when a head is chosen, saying so on that head only" do
    instance("bravo", num_cpus: 4)
    instance("alpha", power_state: "off", num_cpus: 1)
    instance("charlie", in_state: false, power_state: nil, num_cpus: nil, memory_mb: nil, disk_gb: nil)
    chosen = -> { page.css(".cols a[aria-current]").map { _1.text.squish } }
    get instances_path
    expect(names).to eq(%w[charlie alpha bravo])
    expect(chosen.call).to eq([ "Status ↑, sorted ascending" ])
    expect(page.css(".cols a").pluck("href")).to eq([ instances_path(sort: "name"), instances_path(sort: "size"), instances_path(sort: "status", dir: "desc") ])
    get instances_path(sort: "name")
    expect([ names, chosen.call ]).to eq([ %w[alpha bravo charlie], [ "Instance ↑, sorted ascending" ] ])
    expect(page.at_css(".cols a")["href"]).to eq(instances_path(sort: "name", dir: "desc"))
    get instances_path(sort: "name", dir: "desc")
    expect([ names, chosen.call ]).to eq([ %w[charlie bravo alpha], [ "Instance ↓, sorted descending" ] ])
    expect(page.at_css(".cols a")["href"]).to eq(instances_path(sort: "name"))
    get instances_path(sort: "status", dir: "desc")
    expect(names).to eq(%w[bravo alpha charlie])
    get instances_path(sort: "size")
    expect(names).to eq(%w[charlie alpha bravo])
    get instances_path(sort: "os")
    expect(names).to eq(%w[charlie alpha bravo])
  end

  it "turns only the chosen column round when descending, and keeps unknown sizes together" do
    instance("delta", num_cpus: 2)
    instance("alpha", num_cpus: 2)
    instance("echo", num_cpus: nil, memory_mb: nil, disk_gb: nil)
    get instances_path(sort: "size", dir: "desc")
    expect(names).to eq(%w[alpha delta echo]) # equal sizes stay by name; the unknown size sorts as smallest
  end

  it "has a menu in each row, never Retire for a protected instance or one no longer in git" do
    vm = instance("web")
    lb = instance("lb", tenant: "legacy/platform", protected: true)
    instance("orphan", in_git: false)
    get instances_path
    expect(item("web").at_css(".mr summary")["aria-label"]).to eq("Actions for web")
    expect(item("web").css(".mr li a").map { [ _1.text, _1["href"] ] })
      .to eq([ [ "Resize", instance_path(vm, tab: "settings", anchor: "resize_heading") ], [ "Services", instance_path(vm, tab: "services") ],
               [ "Retire", instance_path(vm, tab: "settings", anchor: "retire_heading") ] ])
    expect(item("lb").css(".mr li a").map(&:text)).to eq([ "Resize (grow only)", "Services" ])
    expect(item("lb").at_css(".mr a")["href"]).to eq(instance_path(lb, tab: "settings", anchor: "resize_heading"))
    expect(item("orphan").css(".mr li a").map(&:text)).to eq([ "Resize", "Services" ])
  end

  it "says so when there is nothing yet, and while it is being read" do
    get instances_path
    dump("none")
    expect([ text("#instances_total"), text("#no_instances strong") ]).to eq([ "0 instances in 0 tenants", "No instances yet" ])
    expect(page.css("form[action='#{refresh_instances_path}']")).to be_present
    instance("lb", tenant: "legacy/platform")
    Run.create!(job_type: "plan", parameters: { "root" => "legacy/platform" }, root: "legacy/platform", **Run.starter_columns(operator))
    get instances_path
    expect([ text("#instances_total"), text("#refresh_instances") ]).to eq([ "1 instance in 1 tenant", "Refresh" ]) # it only waits, and the others can be read
    get instances_path(tenant: "legacy/platform")
    expect(text("#refresh_instances")).to eq("Reading…")
    Run.last.update!(state: "running", started_at: Time.current)
    get instances_path
    expect(text("#refresh_instances")).to eq("Reading…")
    expect(page.css("turbo-cable-stream-source").size).to eq(2) # runs too: one that fails changes no instance
  end
end

require "rails_helper"

# The instance page's header, banner, facts, tabs and Overview (NEW-LOOK; mockup instance-page-v3.html).
RSpec.describe "Instance page", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  COLORS = { "grn" => :ok, "amb" => :warn, "red" => :fail, "gry" => :none }.freeze

  # The Health card's rows: { what => [ its tile's level, its words, where it leads ] }.
  def health = page.css(".hrs .hr").to_h { [ _1["id"].delete_prefix("health_").to_sym, [ COLORS.fetch(_1.at_css(".ico")["class"].split.last), _1.at_css(".ht small").text.squish, _1.at_css(".hit")&.[]("href") ] ] }

  # The one banner: [ kind, title, detail, where it leads ].
  def banner = page.at_css(".ask")&.then { [ _1["class"].delete_prefix("ask "), _1.at_css("strong").text, _1.at_css("small")&.text&.squish, _1["href"] ] }

  def facts = page.css(".facts > div").to_h { [ _1.at_css("dt").text, _1.at_css("dd").xpath(".//text()[not(ancestor::*[@aria-hidden])]").map { |t| t.text.squish }.reject(&:empty?) ] }

  def tabs = page.css("nav.tabs a").map { [ _1.text.squish, _1["aria-current"] ] }

  let(:fleet) do
    Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, power_state: "on", num_cpus: 2,
                     memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.21", dns_name: "fleet-vm.example.net", os: "Debian 13",
                     observed_at: 5.minutes.ago, protected: true)
  end
  let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", **Run.starter_columns(Audit::SYSTEM)) }

  def services(entries) = InstanceService.create!(tenant: "legacy/fleet", name: "fleet", state: "generated", services: entries, commit_sha: "a" * 40, synced_at: Time.current)

  def disk(bytes, capacity, days_ago: 0) = SizeSample.create!(tenant: "legacy/fleet", name: "fleet", kind: "filesystem", subject: "/", bytes:, capacity:, taken_at: days_ago.days.ago)

  it "heads the page with its state, protection, facts and actions, and opens on Overview" do
    get instance_path(fleet)
    expect(response).to have_http_status(:ok)
    expect(page.at_css("h1").text).to eq("fleet")
    expect(page.at_css(".top p").text.squish).to eq("Running in fleet (Legacy) Legacy Protected")
    expect(page.at_css(".back")["href"]).to eq(instances_path)
    expect(facts).to eq("Address" => [ "fleet-vm.example.net", "192.0.2.21" ], "Size" => [ "2 vCPU, 4 GB", "40 GB disk" ], "System" => [ "Debian 13" ],
                        "Tenant" => [ "fleet", "(Legacy)", "Not recorded", ": created before the console" ])
    expect(page.at_css(".cp").to_h).to include("hidden" => "", "aria-label" => "Copy fleet-vm.example.net") # shown by its script
    # No Backups tab: backups are part of PostgreSQL (SERVICES-MARKETPLACE), whose tab comes once it is applied. No Access
    # tab (ACCESS-PORTS): who can reach it is on Overview, its rules on its tenant's Access tab.
    expect(tabs).to eq([ [ "Overview", "page" ], [ "Services", nil ], [ "Disks", nil ], [ "Settings", nil ] ])
    expect(page.css(".card h2").map(&:text)).to eq([ "Health", "Who can reach it", "Recent changes" ])
    expect(banner).to be_nil
  end

  it "says what a size, an address and a network are when they aren't all known, and adds up its disks" do
    new_tenant!("shop", posture: "protected", subnet: "10.28.192.0/28", interface_identifier: "opt9")
    web = placed_vm!("shop", "web-1")
    web.update!(num_cpus: 2, memory_mb: 4096, disk_gb: 40, ipv4: nil, power_state: "off")
    volume = ->(name, **sizes) { Volume.create!(tenant: "shop", address: "module.x.#{name}", path: "x/#{name}.vmdk", name:, instance_name: "web-1", observed_at: Time.current, **sizes) }
    volume.("logs", real_gb: 20)
    get instance_path(web)
    expect(facts).to include("Size" => [ "2 vCPU, 4 GB", "60 GB in 2 disks" ], "Tenant" => [ "shop", "Protected network" ])
    expect(facts["Address"].last).to eq("No IP while stopped")
    expect(page.at_css(".top p").text.squish).to eq("Stopped in shop")
    expect(banner).to eq([ "warn", "web-1 is off", nil, nil ])
    volume.("data")
    web.update!(in_state: false)
    get instance_path(web)
    expect(facts["Size"].last).to eq("40 GB and 2 volumes, as the plan declares")
    expect(page.at_css(".top p").text.squish).to eq("Not created yet, in shop")
    web.update!(dns_name: nil, ipv4: "10.28.192.2")
    get instance_path(web)
    expect(facts["Address"]).to eq([ "10.28.192.2" ])
  end

  it "says an update is available beside its system only where its Settings tab does" do
    build = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "succeeded", **Run.starter_columns(Audit::SYSTEM))
    old, new = %w[w50 w52].map do |week|
      Image.create!(family: "debian13", version: "debian13-2026-#{week}", state: "built", build_run: build, built_at: 1.day.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                    ova_path: "/rails/storage/images/debian13-2026-#{week}/debian13-2026-#{week}.ova")
    end
    new.promote!(actor: operator)
    { old => [ "Update available", "Update available" ], new => [ "This week's image", "Up to date" ] }.each do |image, (fact, state)|
      fleet.update!(ovf_path: image.ova_path, family: "debian13")
      get instance_path(fleet, tab: "settings")
      expect(facts["System"].last).to eq(fact)
      expect(page.at_css("#rebuild_image_state").text).to eq(state)
    end
  end

  it "shows each tab's cards and only those, and falls back to Overview for an unknown tab" do
    { "services" => %w[services_heading], "disks" => %w[system_disk_heading], "settings" => %w[resize_heading retire_heading] }.each do |tab, headings|
      get instance_path(fleet, tab:)
      expect(tabs.to_h.key("page")).to eq(tab.capitalize)
      headings.each { expect(page.at_css("##{_1}")).to be_present, "#{tab}: #{_1}" }
      expect(page.at_css("#health_heading")).to be_nil
      expect(page.at_css("#sizes_heading")).to be_nil # disks are on the Disks tab (INSTANCE-DISKS-TAB)
    end
    get instance_path(fleet, tab: "nope")
    expect(tabs.to_h.key("page")).to eq("Overview")
    # The Backups tab's old address lands on PostgreSQL's Backups card.
    get instance_path(fleet, tab: "backups")
    expect(response).to redirect_to(instance_path(fleet, tab: "postgres", anchor: "backups"))
  end

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def backup_check(state, at: 2.hours.ago, last_backup_at: nil) = BackupCheck.create!(tenant: "legacy/fleet", name: "fleet", kind: "status", state:, summary: "#{state}.", checked_at: at, last_backup_at:)

  def service_check(state, at: 1.hour.ago) = ServiceCheck.create!(tenant: "legacy/fleet", name: "fleet", run:, state:, changed_tasks: state == "drifted" ? 3 : 0, checked_at: at)

  it "says what it doesn't know yet, never as if it were fine, each row leading to its tab" do
    get instance_path(fleet)
    expect(health).to eq(disks: [ :none, "Not measured yet", instance_path(fleet, tab: "disks") ], services: [ :none, "Not recorded", instance_path(fleet, tab: "services") ],
                         configuration: [ :ok, "Nothing changed outside the console", nil ])
    expect(page.at_css("#health_disks .mb").text.squish).to eq("SystemNot measured")
    expect(page.at_css(".hrs").text).not_to include("needs attention")
    fleet.update!(observed_at: nil, last_plan_run: run)
    get instance_path(fleet)
    expect(health[:configuration]).to eq([ :none, "Not read yet", run_path(run) ])
    expect(page.at_css("#instance_state").text).to eq("Not read yet")
  end

  it "marks drift, a drifted service and a filling disk, says so in words, and leads with the most urgent" do
    fleet.update!(drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ])
    services("docker" => {})
    service_check("drifted")
    disk(20.gigabytes, 40.gigabytes, days_ago: 60)
    disk(36.gigabytes, 40.gigabytes)
    get instance_path(fleet)
    full = SizeSample.series_for("legacy/fleet", "fleet").first.full_at.utc.strftime("%-d %B")
    expect(health).to eq(disks: [ :fail, "Almost out of disk, fills by #{full} (needs attention)", instance_path(fleet, tab: "disks") ],
                         services: [ :warn, "3 tasks would change, checked about 1 hour ago (needs attention)", instance_path(fleet, tab: "services") ],
                         configuration: [ :warn, "1 difference (needs attention)", instance_path(fleet, tab: "overview", anchor: "drift_heading") ])
    expect(page.at_css("#health_disks .mb").text.squish).to eq("System90%")
    expect(page.at_css("#health_disks .ub rect.hot")["width"]).to eq("90.0%")
    expect(page.at_css("#drift_heading")).to be_present
    expect(banner).to eq([ "bad", "Almost out of disk", "90% used. 2 more things to look at", instance_path(fleet, tab: "disks") ])
    expect(tabs.map(&:first)).to eq([ "Overview1, 1 needs you", "Services1, 1 needs you", "Disks1, 1 needs you", "Settings" ])
    # The list says the same.
    get instances_path
    expect(page.at_css("#instance_#{fleet.id} .stt").text.squish).to eq("Almost out of disk 90% used; 2 more")
  end

  describe "with a change of its own" do
    def change!(state, **attributes)
      ChangeRequest.new(root: "legacy/fleet", title: "Resize fleet", kind: "resize", state:, files: [ { "write" => { "name" => "fleet" } } ], **ChangeRequest.requested_by(operator), **attributes).tap do |change|
        change.target_path = Generated::Writer.path_for("legacy/fleet", "fleet")
        change.save!(validate: false)
      end
    end

    it "leads with one to approve, lists the newest four and links to them all" do
      5.times { |i| change!("applied", created_at: (i + 1).days.ago) }
      waiting = change!("waiting_for_approval")
      get instance_path(fleet)
      expect(banner).to eq([ "wait", "Approve a change", "Resize fleet", change_request_path(waiting) ])
      expect(page.css(".rc li").map { _1.at_css("small").text.squish }).to eq([ "Waiting for you", *[ 1, 2, 3 ].map { |i| "#{i == 1 ? 'Yesterday' : i.days.ago.utc.strftime('%-d %b')}, #{operator.email}" } ])
      expect(page.css(".rc a").first["href"]).to eq(change_request_path(waiting))
      expect(page.at_xpath("//h2[text()='Recent changes']/following-sibling::span/a")["href"]).to eq(activity_path(instance: "legacy/fleet/fleet"))
    end

    it "says what came of one that isn't done" do
      change!("rejected")
      get instance_path(fleet)
      expect(page.at_css(".rc small").text.squish).to eq("Rejected, less than a minute ago, #{operator.email}")
      expect(banner).to be_nil
    end
  end

  describe "its services, backups and fleet agent, each a row of its own" do
    let(:installed) { { "docker" => {}, "postgres" => {}, "backup_agent" => { "databases" => [ "fleet" ] } } }
    let(:backups) { instance_path(fleet, tab: "postgres", anchor: "backups") }

    def nights = page.at_css("#health_backups .nt")

    before { services(installed) }

    it "says when all is well, with the last backup and check" do
      service_check("in_sync", at: 1.day.ago)
      backup_check("ok", last_backup_at: 5.hours.ago)
      disk(10.gigabytes, 40.gigabytes)
      get instance_path(fleet)
      dump("health-ok")
      expect(health.transform_values { _1.first(2) }).to eq(backups: [ :ok, "Last one about 5 hours ago" ], disks: [ :ok, "Enough room" ], services: [ :ok, "As they should be, checked 1 day ago" ],
                                                            configuration: [ :ok, "Nothing changed outside the console" ])
      expect(health[:backups].last).to eq(backups)
      expect(banner).to be_nil
      BackupCheck.update_all(last_backup_at: nil)
      get instance_path(fleet)
      expect(health[:backups].first(2)).to eq([ :ok, "As they should be" ])
    end

    it "says when a disk would be full, and when its size is old" do
      disk(10.gigabytes, 40.gigabytes, days_ago: 80)
      disk(20.gigabytes, 40.gigabytes)
      get instance_path(fleet)
      expect(health[:disks].first(2)).to eq([ :ok, "Not full before #{SizeSample.series_for('legacy/fleet', 'fleet').first.full_at.utc.strftime('%B %Y')}" ])
      SizeSample.update_all("taken_at = taken_at - interval '5 days'")
      get instance_path(fleet)
      expect(health[:disks].first(2)).to eq([ :none, "Last read 5 days ago" ])
    end

    it "shows a backup waiting, a problem, a failed check or a failed restore test, as the bell does" do
      backup_check("waiting", at: 3.hours.ago)
      get instance_path(fleet)
      expect(health[:backups]).to eq([ :warn, "Backup waiting (needs attention)", backups ])
      backup_check("problem", last_backup_at: 2.days.ago)
      get instance_path(fleet)
      dump("health-backups-problem")
      expect(health[:backups]).to eq([ :fail, "Backup problem, last one 2 days ago (needs attention)", backups ])
      expect(banner).to eq([ "bad", "Backup problem", "Checked about 2 hours ago", backups ])
      backup_check("failed", at: 1.minute.ago)
      get instance_path(fleet)
      expect(health[:backups].first(2)).to eq([ :fail, "Backup check failed (needs attention)" ])
      backup_check("ok", at: Time.current)
      BackupCheck.create!(tenant: "legacy/fleet", name: "fleet", kind: "restore_test", state: "failed", summary: "It didn't start.", checked_at: Time.current)
      get instance_path(fleet)
      expect(health[:backups].first(2)).to eq([ :fail, "Restore test failed (needs attention)" ])
      expect(banner.first(2)).to eq([ "bad", "Restore test of fleet failed" ])
    end

    it "says a database without a policy isn't copied anywhere, and shows no nights" do
      InstanceService.for(fleet).update!(services: { "postgres" => {} })
      get instance_path(fleet)
      expect(health[:backups]).to eq([ :warn, "Its database isn't copied anywhere (needs attention)", backups ])
      expect(nights).to be_nil
      expect(banner).to eq([ "warn", "fleet has no backup", "Its database isn't copied anywhere", backups ])
    end

    it "shows no Backups row without a database, whatever an old check said" do
      backup_check("problem")
      InstanceService.for(fleet).update!(services: { "docker" => {} })
      get instance_path(fleet)
      expect(health.keys).to eq(%i[disks services configuration])
    end

    it "shows the last 14 nights, the same in words" do
      get instance_path(fleet)
      expect(health[:backups].first(2)).to eq([ :none, "Not checked yet" ])
      expect(nights["aria-label"]).to eq("Last 14 nights: 14 with nothing recorded")
      backup_check("problem", at: Time.current)
      get instance_path(fleet)
      expect(nights.css("i").map { _1["class"] }).to eq([ nil ] * 13 + [ "bad" ])
      expect(nights["aria-label"]).to eq("Last 14 nights: 1 with a problem, 13 with nothing recorded")
    end

    it "keeps the services' own state apart from the backups' and the agent's" do
      service_check("drifted")
      backup_check("problem")
      get instance_path(fleet)
      expect(health[:services].first(2)).to eq([ :warn, "3 tasks would change, checked about 1 hour ago (needs attention)" ])
      service_check("failed", at: Time.current)
      get instance_path(fleet)
      expect(health[:services].first(2)).to eq([ :fail, "Check failed less than a minute ago (needs attention)" ])
      service_check("in_sync", at: Time.current)
      get instance_path(fleet)
      expect(health[:services].first).to eq(:ok)
      ServiceCheck.delete_all
      get instance_path(fleet)
      expect(health[:services].first(2)).to eq([ :none, "Not checked yet" ])
      Run.create!(job_type: "service_check", parameters: { "instance" => "fleet" }, root: "legacy/fleet", state: "running", started_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
      get instance_path(fleet)
      expect(health[:services].first(2)).to eq([ :none, "Checking now" ])
    end

    it "shows an installed fleet agent as the worker last read it, at the anchor the bell leads to" do
      InstanceService.for(fleet).update!(services: installed.merge("fleet_agent" => {}))
      { "offline" => [ :fail, "Offline in fleet-cmdb (needs attention)" ], "stale" => [ :warn, "Stale in fleet-cmdb (needs attention)" ], "online" => [ :ok, "Online in fleet-cmdb" ],
        "pending" => [ :none, "Pending in fleet-cmdb" ], "active" => [ :none, "Enrolled, no heartbeat yet" ] }.each do |liveness, words|
        fleet.update!(fleet_host_id: 7, fleet_liveness: liveness, fleet_read_at: 1.hour.ago)
        get instance_path(fleet)
        expect(health[:agent].first(2)).to eq(words)
      end
      fleet.update!(fleet_liveness: "offline")
      get instance_path(fleet)
      expect(banner).to eq([ "bad", "Fleet agent offline", nil, instance_path(fleet, tab: "overview", anchor: "agent_heading") ])
      expect(page.at_css("#agent_heading").text).to eq("Fleet agent")
      InstanceService.for(fleet).update!(services: installed) # removed: its host says nothing here
      get instance_path(fleet)
      expect(health.keys).not_to include(:agent)
    end
  end

  it "says when it isn't in git or in vSphere, and when its services file is edited or empty" do
    fleet.update!(in_git: false)
    services("docker" => {})
    get instance_path(fleet)
    expect(health[:configuration].first(2)).to eq([ :warn, "No longer in git (needs attention)" ])
    expect(page.at_css("[aria-labelledby=drift_heading]").text).to include("Its instance file was removed. It is protected, so no plan may remove it.")
    fleet.update!(protected: false, in_git: true, in_state: false)
    InstanceService.for(fleet).update!(state: "edited", problem: "edited by hand")
    get instance_path(fleet)
    expect(health[:configuration].first(2)).to eq([ :warn, "Not created yet (needs attention)" ])
    expect(health[:services].first(2)).to eq([ :warn, "Edited by hand (needs attention)" ])
    InstanceService.for(fleet).update!(state: "generated", services: {})
    get instance_path(fleet)
    expect(health[:services].first(2)).to eq([ :none, "None installed" ])
  end

  it "reads the newest check, sizes and services once, however many there are" do
    services("docker" => {}, "postgres" => {}, "backup_agent" => { "databases" => [ "fleet" ] })
    reads = lambda do
      count = 0
      seen = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      get instance_path(fleet)
      count
    ensure
      ActiveSupport::Notifications.unsubscribe(seen)
    end
    reads.call
    before = reads.call
    20.times { |i| backup_check("ok", at: i.days.ago, last_backup_at: i.days.ago) }
    30.times { |i| disk((10 + i).gigabytes, 80.gigabytes, days_ago: 60 - i) }
    expect(reads.call).to be <= before + 1 # the restore test's, once there is a check
  end

  it "says when a plan is running, and Refresh keeps the tab" do
    get instance_path(fleet)
    expect(page.at_css("#updating")).to be_nil
    expect(page.css("turbo-cable-stream-source").size).to eq(1) # instances only
    plan = Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "running", **Run.starter_columns(Audit::SYSTEM))
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40) # a service's tab is a role's name
    get instance_path(fleet, tab: "settings")
        expect(tabs.to_h.key("page")).to eq("Settings")
    # As after an apply, whose refresh plan reads the VM again (owner, 2026-12-14): linked, and followed live until it ends.
    expect(page.at_css("#updating").text.squish).to eq("Updating from vSphere: Plan ##{plan.id} is reading fleet again. This page updates when it ends.")
    expect(page.at_css("#updating a")["href"]).to eq(run_path(plan))
    File.write(File.join(ENV["RUN_DUMPS"], "instance-updating.html"), response.body) if ENV["RUN_DUMPS"]
    expect(page.css("turbo-cable-stream-source").size).to eq(2) # instances and runs
    expect(page.at_css("form[action^='#{refresh_instances_path}'][action*='tab=settings']")).to be_present
    post refresh_instances_path(tenant: "legacy/fleet", instance_id: fleet.id, tab: "postgres")
    expect(response).to redirect_to(instance_path(fleet, tab: "postgres"))
    post refresh_instances_path(tenant: "legacy/fleet", instance_id: fleet.id, tab: "bogus")
    expect(response).to redirect_to(instance_path(fleet))
  end

  it "answers a refused form on its own tab, and sends redirects back to the tab they came from" do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    post retire_instance_path(fleet), params: { confirm_name: "wrong" }
    expect(tabs.to_h.key("page")).to eq("Settings")
    post resize_instance_path(fleet), params: { check: "1", resize: { size: "custom" } }
    expect(tabs.to_h.key("page")).to eq("Settings")
    post install_service_instance_path(fleet), params: { services_request: { service: "nope" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(tabs.to_h.key("page")).to eq("Services")
    # PostgreSQL isn't applied on fleet, so a refused backups form shows the Services tab, where it can be installed.
    post change_backups_instance_path(fleet), params: { backup_policy: { backup_method: "none" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(tabs.to_h.key("page")).to eq("Services")
    post check_services_instance_path(fleet)
    expect(response).to redirect_to(instance_path(fleet, tab: "services"))
    post check_backups_instance_path(fleet)
    expect(response).to redirect_to(instance_path(fleet, tab: "postgres", anchor: "backups"))
  end
end

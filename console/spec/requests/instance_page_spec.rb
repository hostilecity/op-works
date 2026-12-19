require "rails_helper"

# The instance page's header, health rail and tabs (INSTANCE-REDESIGN; mockups instance-v2-*.html).
RSpec.describe "Instance page", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  # Each signal as "Label | value | detail", with its level from the mark's class.
  def rail = page.css(".signal-rail li a").map { [ _1["class"][/signal-(\w+)\z/, 1], _1.xpath("./span").map { |s| s.text.squish }.join(" | ") ] }

  def tabs = page.css("nav[aria-label] a.tab-link").map { [ _1.text.squish, _1["aria-current"] ] }

  let(:fleet) do
    Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, power_state: "on", num_cpus: 2,
                     memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.21", dns_name: "fleet-vm.example.net", os: "Debian 13",
                     observed_at: Time.utc(2026, 12, 4, 14, 2), protected: true)
  end
  let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", **Run.starter_columns(Audit::SYSTEM)) }

  def services(entries) = InstanceService.create!(tenant: "legacy/fleet", name: "fleet", state: "generated", services: entries, commit_sha: "a" * 40, synced_at: Time.current)

  def disk(bytes, capacity, days_ago: 0) = SizeSample.create!(tenant: "legacy/fleet", name: "fleet", kind: "filesystem", subject: "/", bytes:, capacity:, taken_at: days_ago.days.ago)

  it "heads the page with its state, protection, facts and actions, and opens on Overview" do
    get instance_path(fleet)
    expect(response).to have_http_status(:ok)
    expect(page.text).to include("Running", "Protected")
    expect(page.css("dl div").map { _1.css("dt, dd").map(&:text).join(" ").squish })
      .to eq([ "Tenant fleet (Legacy) Legacy", "Address fleet-vm.example.net, 192.0.2.21", "Size, as vSphere reports 2 vCPU, 4 GB, 40 GB", "Operating system Debian 13", "Network Not recorded: created before the console" ])
    expect(page.css("a.btn-outline").map { [ _1.text, _1["href"] ] }).to eq([ [ "Resize", instance_path(fleet, tab: "settings", anchor: "resize_heading") ] ])
    # No Backups tab: backups are part of PostgreSQL (SERVICES-MARKETPLACE), whose tab comes once it is applied. No Access
    # tab (ACCESS-PORTS): its exposed ports are on the Overview's Network card.
    expect(tabs).to eq([ [ "Overview", "page" ], [ "Services", nil ], [ "Settings", nil ] ])
    expect(page.at_css("#drift_heading").text).to eq("Configuration")
    expect(page.at_css("#details_heading, #agent_heading")).to be_present
    expect(page.at_css("#services_heading, #resize_heading, #backups_heading")).to be_nil
  end

  it "shows each tab's cards and only those, and falls back to Overview for an unknown tab" do
    { "services" => %w[services_heading], "settings" => %w[resize_heading retire_heading] }.each do |tab, headings|
      get instance_path(fleet, tab:)
      expect(tabs.to_h.key("page")).to eq(tab.capitalize)
      headings.each { expect(page.at_css("##{_1}")).to be_present, "#{tab}: #{_1}" }
      expect(page.at_css("#drift_heading")).to be_nil
      expect(page.at_css("#sizes_heading")).to be_nil # disks are on Disks (VOLUME-DISKS)
    end
    get instance_path(fleet, tab: "nope")
    expect(tabs.to_h.key("page")).to eq("Overview")
    # The Backups tab's old address lands on PostgreSQL's Backups card.
    get instance_path(fleet, tab: "backups")
    expect(response).to redirect_to(instance_path(fleet, tab: "postgres", anchor: "backups"))
  end

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def backup_check(state, at: 2.hours.ago) = BackupCheck.create!(tenant: "legacy/fleet", name: "fleet", kind: "status", state:, summary: "#{state}.", checked_at: at)

  def service_check(state, at: 1.hour.ago) = ServiceCheck.create!(tenant: "legacy/fleet", name: "fleet", run:, state:, changed_tasks: state == "drifted" ? 3 : 0, checked_at: at)

  it "says what it doesn't know yet on the rail, linking each signal to its tab: no Backups or Fleet agent signals (owner, 2026-12-17)" do
    get instance_path(fleet)
    expect(rail).to eq([ [ "ok", "Configuration | In step | Checked 4 Dec 14:02 UTC" ], [ "none", "Services | Not recorded | The next plan records them" ],
                         [ "none", "Disk | Not measured | Read daily over SSH" ] ])
    expect(page.css(".signal-rail a").map { _1["href"][/tab=(\w+)/, 1] }).to eq([ "overview", "services", nil ])
    expect(page.css(".signal-rail a").last["href"]).to eq(disks_path(instance: "fleet"))
    expect(page.at_css(".signal-rail").text).not_to include("needs attention", "Backups", "Fleet agent")
  end

  it "marks drift, a drifted service and a filling disk, and says so in words" do
    fleet.update!(drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ])
    services("docker" => {})
    service_check("drifted")
    disk(20.gigabytes, 40.gigabytes, days_ago: 60)
    disk(36.gigabytes, 40.gigabytes)
    get instance_path(fleet)
    expect(rail).to eq([ [ "warn", "Configuration | 1 difference (needs attention) | Checked 4 Dec 14:02 UTC" ],
                         [ "warn", "Services | 3 tasks would change (needs attention) | Checked about 1 hour ago" ],
                         [ "fail", "Disk | 90% used (needs attention) | Fills by #{SizeSample.series_for('legacy/fleet', 'fleet').first.full_at.utc.to_date.to_fs(:long)}" ] ])
  end

  describe "the Services signal, which sums up the services, PostgreSQL's backups and the fleet agent" do
    def signal = rail[1]

    def href = page.css(".signal-rail a")[1]["href"]

    before { services("docker" => {}, "postgres" => {}, "backup_agent" => { "databases" => [ "fleet" ] }) }

    it "says in sync when nothing needs attention" do
      service_check("in_sync", at: 1.day.ago)
      backup_check("ok")
      disk(10.gigabytes, 40.gigabytes)
      get instance_path(fleet)
      dump("rail-ok")
      expect(signal).to eq([ "ok", "Services | 3 services, in sync | Checked 1 day ago" ])
      expect(href).to eq(instance_path(fleet, tab: "services"))
    end

    it "shows a backup waiting, a backup problem, or a failed backup check, on the PostgreSQL tab's Backups card" do
      service_check("in_sync")
      backup_check("waiting", at: 3.hours.ago)
      get instance_path(fleet)
      expect(signal).to eq([ "warn", "Services | Backup waiting (needs attention) | Checked about 3 hours ago" ])
      expect(href).to eq(instance_path(fleet, tab: "postgres", anchor: "backups"))
      backup_check("problem")
      get instance_path(fleet)
      dump("rail-backups-problem")
      expect(signal).to eq([ "fail", "Services | Backup problem (needs attention) | Checked about 2 hours ago" ])
      expect(href).to eq(instance_path(fleet, tab: "postgres", anchor: "backups"))
      backup_check("failed", at: Time.current)
      get instance_path(fleet)
      expect(signal).to eq([ "fail", "Services | Backup check failed (needs attention) | Checked less than a minute ago" ])
    end

    it "puts a failure before a warning, and a check before backups at the same level, counting what waits behind it" do
      service_check("drifted")
      backup_check("problem")
      get instance_path(fleet)
      expect(signal).to eq([ "fail", "Services | Backup problem (needs attention) | Checked about 2 hours ago; 1 more" ])
      service_check("failed", at: Time.current)
      get instance_path(fleet)
      expect(signal).to eq([ "fail", "Services | Check failed (needs attention) | Checked less than a minute ago; 1 more" ])
      expect(href).to eq(instance_path(fleet, tab: "services"))
    end

    it "shows a backup problem before the services are checked" do
      backup_check("problem")
      get instance_path(fleet)
      expect(signal).to eq([ "fail", "Services | Backup problem (needs attention) | Checked about 2 hours ago" ])
    end

    # The agent card's words and its status mark's colour (nil when neutral).
    def card_mark
      card = page.at_css("[aria-labelledby=agent_heading] p")
      [ card.text.squish, card.at_css("svg > :first-child")&.[]("fill") ]
    end

    it "fails for an installed fleet agent offline in fleet-cmdb and warns for one stale, as the worker last read it, on its card" do
      service_check("in_sync")
      InstanceService.for(fleet).update!(services: { "docker" => {}, "postgres" => {}, "backup_agent" => { "databases" => [ "fleet" ] }, "fleet_agent" => {} })
      fleet.update!(fleet_host_id: 7, fleet_liveness: "offline", fleet_read_at: 1.hour.ago)
      get instance_path(fleet)
      dump("rail-agent-offline")
      expect(signal).to eq([ "fail", "Services | Agent offline (needs attention) | As fleet-cmdb reports" ])
      expect(href).to eq(instance_path(fleet, tab: "overview", anchor: "agent_heading"))
      expect(card_mark).to eq([ "Offline in fleet-cmdb", "var(--color-fail)" ])
      fleet.update!(fleet_liveness: "stale")
      get instance_path(fleet)
      expect(signal).to eq([ "warn", "Services | Agent stale (needs attention) | As fleet-cmdb reports" ])
      expect(card_mark).to eq([ "Stale in fleet-cmdb", "var(--color-warn)" ])
      { "online" => [ "Online in fleet-cmdb", "var(--color-ok)" ], "pending" => [ "Pending in fleet-cmdb", nil ], "active" => [ "Enrolled, no heartbeat yet", nil ] }.each do |liveness, mark|
        fleet.update!(fleet_liveness: liveness)
        get instance_path(fleet)
        expect(signal).to eq([ "ok", "Services | 4 services, in sync | Checked about 1 hour ago" ])
        expect(card_mark).to eq(mark)
      end
      expect(page.at_css("[aria-labelledby=agent_heading] .dot-status.dot-off").text).to eq("Enrolled, no heartbeat yet") # neutral
    end

    it "says nothing of an offline host when the services file doesn't list the agent (removed, or never installed)" do
      service_check("in_sync")
      fleet.update!(fleet_host_id: 7, fleet_liveness: "offline", fleet_read_at: 1.hour.ago)
      get instance_path(fleet)
      expect(signal).to eq([ "ok", "Services | 3 services, in sync | Checked about 1 hour ago" ])
    end

    it "says nothing of a backup check without a backup policy on main" do
      service_check("in_sync")
      backup_check("problem")
      InstanceService.for(fleet).update!(services: { "docker" => {}, "postgres" => {} })
      get instance_path(fleet)
      expect(signal).to eq([ "ok", "Services | 2 services, in sync | Checked about 1 hour ago" ])
    end
  end

  it "covers the remaining rail states: gone from git, no checks yet, a hand-edited or empty services file" do
    fleet.update!(in_git: false)
    services("backup_agent" => { "databases" => [ "fleet" ] })
    get instance_path(fleet)
    expect(rail.map(&:last).first(2)).to eq([ "Configuration | No longer in git (needs attention) | Protected: never destroyed", "Services | 1 service | Not checked yet" ])
    fleet.update!(protected: false, in_git: true, in_state: false)
    InstanceService.for(fleet).update!(state: "edited", problem: "edited by hand")
    backup_check("problem")
    get instance_path(fleet)
    expect(rail.map(&:last).first(2)).to eq([ "Configuration | Not created yet (needs attention) | In git, created at the next apply",
                                              "Services | Edited by hand (needs attention) | Not the console's file" ])
    fleet.update!(in_git: false, in_state: true)
    InstanceService.for(fleet).update!(state: "generated", services: {})
    get instance_path(fleet)
    expect(rail.map(&:last).first(2)).to eq([ "Configuration | No longer in git (needs attention) | Applying main would destroy it", "Services | None | No services on main" ])
  end

  it "warns of whichever filesystem fills first, not only the root, and doesn't call a stale reading current" do
    SizeSample.create!(tenant: "legacy/fleet", name: "fleet", kind: "filesystem", subject: "/", bytes: 10.gigabytes, capacity: 40.gigabytes, taken_at: 30.days.ago)
    SizeSample.create!(tenant: "legacy/fleet", name: "fleet", kind: "filesystem", subject: "/var", bytes: 20.gigabytes, capacity: 40.gigabytes, taken_at: 30.days.ago)
    now = Time.current
    SizeSample.create!(tenant: "legacy/fleet", name: "fleet", kind: "filesystem", subject: "/", bytes: 10.gigabytes, capacity: 40.gigabytes, taken_at: now)
    SizeSample.create!(tenant: "legacy/fleet", name: "fleet", kind: "filesystem", subject: "/var", bytes: 36.gigabytes, capacity: 40.gigabytes, taken_at: now)
    get instance_path(fleet)
    level, text = rail.last
    expect([ level, text ]).to eq([ "fail", "Disk | 90% used of /var (needs attention) | Fills by #{SizeSample.series_for('legacy/fleet', 'fleet').find { _1.subject == '/var' }.full_at.utc.to_date.to_fs(:long)}" ])
    expect(page.css(".signal-rail a").last["href"]).to eq(disks_path(instance: "fleet"))

    SizeSample.delete_all
    disk(36.gigabytes, 40.gigabytes, days_ago: 5)
    get instance_path(fleet)
    expect(rail.last).to eq([ "none", "Disk | 90% used | Last read 5 days ago" ])
    disk(20.gigabytes, 40.gigabytes)
    get instance_path(fleet)
    expect(rail.last).to eq([ "ok", "Disk | 50% used | 20 GB of 40 GB" ])
  end

  it "says when a plan is running, and Refresh keeps the tab" do
    get instance_path(fleet)
    expect(page.at_css("#updating")).to be_nil
    expect(page.css("turbo-cable-stream-source").size).to eq(1) # instances only
    plan = Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "running", **Run.starter_columns(Audit::SYSTEM))
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40) # a service's tab is a role's name
    get instance_path(fleet, tab: "settings")
    expect(rail.first.last).to eq("Configuration | In step | Planning now")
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

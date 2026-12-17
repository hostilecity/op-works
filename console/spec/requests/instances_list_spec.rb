require "rails_helper"

# The Instances list (INSTANCES-TABLE, FR-1.2, FR-1.3; mockup instances-v2.html): attention first, chips for the
# instance page's signals at warning or failure, filters as query parameters, sortable headers, and a row menu.
RSpec.describe "Instances list", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def names = page.css("tbody td.c-name > a").map(&:text)

  def chips(name) = page.xpath("//tbody/tr[td[@class='c-name']/a[text()='#{name}']]//a[contains(@class, 'attention-chip')]")

  def segments = page.css("nav.segmented a").map { [ _1.text.squish, _1["aria-current"] ] }

  let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", **Run.starter_columns(Audit::SYSTEM)) }

  def instance(name, tenant: "legacy/fleet", **attributes)
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40,
                     ipv4: "192.0.2.#{Instance.count + 10}", dns_name: "#{name}-vm.example.net", family: "debian13", observed_at: 1.hour.ago, **attributes)
  end

  # An instance with a failed services check, a backup problem and a disk at 85%: three chips, read from three tables.
  def troubled(name, tenant: "legacy/fleet", **attributes)
    instance(name, tenant:, **attributes).tap do |vm|
      InstanceService.create!(tenant:, name:, state: "generated", services: { "docker" => {}, "backup_agent" => { "databases" => [ "app" ] } }, commit_sha: "a" * 40,
                              synced_at: Time.current)
      ServiceCheck.create!(tenant:, name:, run:, state: "failed", checked_at: 2.hours.ago)
      ServiceCheck.create!(tenant:, name:, run:, state: "in_sync", checked_at: 3.hours.ago)
      BackupCheck.create!(tenant:, name:, kind: "status", state: "ok", summary: "Fine.", checked_at: 3.hours.ago)
      BackupCheck.create!(tenant:, name:, kind: "status", state: "waiting", summary: "No backup yet.", checked_at: 1.hour.ago)
      SizeSample.create!(tenant:, name:, kind: "filesystem", subject: "/", bytes: 34.gigabytes, capacity: 40.gigabytes, taken_at: 1.hour.ago)
      vm.reload
    end
  end

  it "puts instances needing attention first, then by name, with an edge red for a failure and amber for a warning" do
    instance("alpha")
    troubled("zulu")
    instance("mike", power_state: "off")
    instance("kilo", drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ])
    get instances_path
    expect(names).to eq(%w[kilo mike zulu alpha])
    expect(page.css("tbody tr").map { _1["class"] }).to eq([ "row-warn", "row-fail", "row-fail", "" ])
    expect(page.text).to include("4 instances, 3 need attention", "Sorted by attention, then name.")
    expect(page.css("th[aria-sort]")).to be_empty
    # The old list's note about later phases is gone: services and backups show as chips (owner, 2026-12-12).
    expect(page.text).not_to include("fill in with their phases", "live enrollment is fleet-cmdb's to show")
  end

  it "shows each signal at warning or failure as a chip with the rail's words, its level in words, linking to its tab" do
    vm = troubled("zulu")
    instance("calm")
    get instances_path
    # Backups have no chip of their own: they are in the Services signal (owner, 2026-12-17), whose failed check outranks
    # the waiting backup.
    expect(chips("zulu").map { _1.text.squish }).to eq([ "Failure: Services: Check failed", "Warning: Disk: 85% used" ])
    expect(chips("zulu").map { _1.at_css(".sr-only").text }).to eq([ "Failure: ", "Warning: " ])
    expect(chips("zulu").map { _1["class"] }).to eq(%w[fail warn].map { "attention-chip attention-#{_1}" })
    expect(chips("zulu").pluck("href")).to eq([ instance_path(vm, tab: "services"), instance_path(vm, tab: "services", anchor: "sizes_heading") ])
    expect(chips("calm")).to be_empty
    expect(page.css("td.c-issues.c-empty").size).to eq(1)
  end

  it "shows the size as vCPU and memory, then the disk muted beneath with its current root use, and — when unknown" do
    root = ->(name, taken_at) { SizeSample.create!(tenant: "legacy/fleet", name:, kind: "filesystem", subject: "/", bytes: 30.gigabytes, capacity: 40.gigabytes, taken_at:) }
    troubled("zulu", memory_mb: 6144, disk_gb: 60)
    instance("data", memory_mb: 1536)
    SizeSample.create!(tenant: "legacy/fleet", name: "data", kind: "filesystem", subject: "/srv", bytes: 85.gigabytes, capacity: 100.gigabytes, taken_at: 1.hour.ago)
    instance("stale")
    root.("stale", 4.days.ago)
    instance("fresh")
    instance("nodisk", disk_gb: nil)
    root.("nodisk", 1.hour.ago)
    instance("unknown", in_state: false, power_state: nil, num_cpus: nil, memory_mb: nil, disk_gb: nil)
    get instances_path(sort: "name")
    size = ->(name) { page.at_xpath("//tbody/tr[td[@class='c-name']/a[text()='#{name}']]/td[contains(@class, 'c-size')]") }
    expect(size.("zulu").children.first.text).to eq("2 vCPU, 6 GB memory")
    expect(size.("zulu").at_css("span.sr-only").text).to eq(", ")
    expect(size.("zulu").at_css("span.inst-sub").text).to eq("60 GB disk, 85% used")
    expect(size.("zulu").text).to eq("2 vCPU, 6 GB memory, 60 GB disk, 85% used")
    # Another filesystem's use isn't the VM disk's: the line shows the disk alone, and the chip names /srv.
    expect(size.("data").text).to eq("2 vCPU, 1.5 GB memory, 40 GB disk")
    expect(chips("data").map { _1.text.squish }).to eq([ "Warning: Disk: 85% used of /srv" ])
    # A reading older than STALE_AFTER isn't shown as current.
    expect(size.("stale").at_css("span.inst-sub").text).to eq("40 GB disk")
    expect(size.("fresh").at_css("span.inst-sub").text).to eq("40 GB disk")
    expect(size.("nodisk").text).to eq("2 vCPU, 4 GB memory")
    expect(size.("nodisk").css(".inst-sub, .sr-only")).to be_empty
    expect(size.("unknown").text.squish).to eq("—")
  end

  it "reads the signals for the whole page in the same few queries, however many instances" do
    troubled("one")
    instance("two", ovf_path: "/rails/storage/images/x.ova")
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
    expect(count.call).to eq(few)
    expect(names.size).to eq(6)
  end

  it "filters by name, address or tenant, keeping the other filters, and counts each segment within them" do
    instance("web", power_state: "off")
    instance("db", tenant: "legacy/shadetree", dns_name: "data.example.net")
    troubled("cache", tenant: "legacy/shadetree")
    get instances_path(q: "SHADETREE")
    expect(names).to eq(%w[cache db])
    expect(segments).to eq([ [ "All 2", "page" ], [ "Needs attention 1", nil ], [ "Stopped 0", nil ] ])
    get instances_path(q: "data.example")
    expect(names).to eq(%w[db])
    get instances_path(q: "192.0.2.10")
    expect(names).to eq(%w[web])
    get instances_path(q: "nothing-like-it")
    expect(page.at_css("tbody").text.squish).to eq("No instances match. Show all")
    expect(page.at_css("#instance_filter")["value"]).to eq("nothing-like-it")
    expect(page.css("nav.segmented a").pluck("href")).to eq([ instances_path(q: "nothing-like-it"), instances_path(q: "nothing-like-it", show: "attention"),
                                                             instances_path(q: "nothing-like-it", show: "stopped") ])
  end

  it "shows only those needing attention, or only the stopped ones, as linkable query parameters" do
    instance("web", power_state: "off")
    instance("calm")
    troubled("cache", tenant: "legacy/shadetree")
    get instances_path(show: "attention")
    expect(names).to eq(%w[cache web])
    expect(segments).to eq([ [ "All 3", nil ], [ "Needs attention 2", "page" ], [ "Stopped 1", nil ] ])
    get instances_path(show: "stopped")
    expect(names).to eq(%w[web])
    expect(page.css("#instance_filters input[type=hidden][name=show]").pluck("value")).to eq(%w[stopped])
    get instances_path(show: "bogus")
    expect(names).to eq(%w[cache web calm])
  end

  it "filters by operating system, Unknown being an instance without a known family" do
    instance("deb")
    instance("ubu", family: "ubuntu2604")
    instance("old", family: nil)
    get instances_path(os: "ubuntu2604")
    expect(names).to eq(%w[ubu])
    expect(page.css("#instance_os option").map { [ _1.text, _1["value"], _1["selected"] ] })
      .to eq([ [ "All systems", "", nil ], [ "Debian 13", "debian13", nil ], [ "Ubuntu 26.04 LTS", "ubuntu2604", "selected" ], %w[Unknown unknown] + [ nil ] ])
    get instances_path(os: "unknown")
    expect(names).to eq(%w[old])
    get instances_path(os: "windows")
    expect(names.size).to eq(3)
  end

  it "keeps the chosen tenant in its filters and links" do
    instance("deb")
    instance("lb", tenant: "legacy/platform", power_state: "off")
    get instances_path(tenant: "legacy/platform", show: "stopped", sort: "size")
    expect(names).to eq(%w[lb])
    expect(page.css("tbody td.c-name .inst-sub")).to be_empty
    expect(page.css("nav.segmented a").first["href"]).to eq(instances_path(tenant: "legacy/platform", sort: "size"))
    expect(page.css("#instance_filters input[type=hidden]").to_h { [ _1["name"], _1["value"] ] }).to eq("show" => "stopped", "sort" => "size")
    # The Tenant select in the filter row (PROJECT-PAGES, TENANT-RENAME; mockup instances-project.html), with a new and a
    # legacy tenant of one name as separate options, the count naming the tenant and linking to its page, no Request VM
    # (a legacy tenant takes no new VMs), and Clear.
    expect(page.css("select#instance_tenant option").map { [ _1.text, _1["value"] ] })
      .to eq([ [ "All tenants", "" ], [ "fleet (Legacy)", "legacy/fleet" ], [ "homealert (Legacy)", "legacy/homealert" ], [ "platform (Legacy)", "legacy/platform" ],
               [ "shadetree (Legacy)", "legacy/shadetree" ] ])
    expect(page.at_css("select#instance_tenant option[selected]")["value"]).to eq("legacy/platform")
    expect(page.text.squish).to include("1 instance in platform (Legacy) Legacy, 1 needs attention · platform (Legacy)'s page")
    expect(page.at_css("a[href='#{legacy_tenant_path('platform')}']").text).to eq("platform (Legacy)'s page")
    expect(page.at_css("a[href^='#{new_vm_request_path}']")).to be_nil
    expect(page.at_css("form#instance_filters a[href='#{instances_path}']").text).to eq("Clear")
    expect(page.at_css("#instance_filter")["placeholder"]).to eq("Filter by name or address")
    new_tenant!("fleet")
    get instances_path
    expect(page.css("select#instance_tenant option").map(&:text).first(3)).to eq([ "All tenants", "fleet", "fleet (Legacy)" ])
    expect(page.at_css("a.btn[href='#{new_vm_request_path}']").text).to eq("Request instance")
    get instances_path(tenant: "fleet")
    expect(page.at_css("a.btn[href='#{new_vm_request_path(tenant: 'fleet')}']").text).to eq("Request instance")
  end

  it "sorts by name, status or size when a header is chosen, saying so with aria-sort on that header only" do
    instance("bravo", num_cpus: 4)
    instance("alpha", power_state: "off", num_cpus: 1)
    instance("charlie", in_state: false, power_state: nil, num_cpus: nil, memory_mb: nil, disk_gb: nil)
    get instances_path
    expect(page.css("thead th a").pluck("href")).to eq([ instances_path(sort: "name"), instances_path(sort: "status"), instances_path(sort: "size") ])
    get instances_path(sort: "name")
    expect(names).to eq(%w[alpha bravo charlie])
    expect(page.css("th[aria-sort]").map { [ _1.text.squish, _1["aria-sort"] ] }).to eq([ [ "Name ↑", "ascending" ] ])
    expect(page.at_css("th[aria-sort] a")["href"]).to eq(instances_path(sort: "name", dir: "desc"))
    get instances_path(sort: "name", dir: "desc")
    expect(names).to eq(%w[charlie bravo alpha])
    expect(page.at_css("th[aria-sort]")["aria-sort"]).to eq("descending")
    expect(page.at_css("th[aria-sort] a")["href"]).to eq(instances_path(sort: "name"))
    expect(page.text).to include("Sorted by name, descending.")
    get instances_path(sort: "status")
    expect(names).to eq(%w[charlie bravo alpha])
    get instances_path(sort: "size")
    expect(names).to eq(%w[charlie alpha bravo])
    expect(page.at_css("th[aria-sort]").text.squish).to eq("Size ↑")
    get instances_path(sort: "os", dir: "desc")
    expect(names).to eq(%w[alpha charlie bravo])
    expect(page.css("th[aria-sort]")).to be_empty
    expect(page.at_css("a:contains('Sort by attention')")).to be_nil
  end

  it "turns only the chosen column round when descending, keeps unknown sizes together, and offers the default order back" do
    instance("delta", num_cpus: 2)
    instance("alpha", num_cpus: 2)
    instance("echo", num_cpus: nil, memory_mb: nil, disk_gb: nil)
    get instances_path(sort: "size", dir: "desc")
    expect(names).to eq(%w[alpha delta echo]) # equal sizes stay by name; the unknown size sorts as smallest
    expect(page.at_css("a:contains('Sort by attention')")["href"]).to eq(instances_path)
    expect(page.at_css("table.inst-table")["role"]).to eq("table")
    expect(page.css("td[role='cell']").size).to eq(3 * 8)
  end

  it "shows the family, the image week and a Support ended chip past the family's support end" do
    build = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "succeeded", **Run.starter_columns(Audit::SYSTEM))
    image = Image.create!(family: "debian13", version: "debian13-2026-w46-2", state: "built", build_run: build, built_at: 3.weeks.ago, commit_sha: "a" * 40,
                          iso_sha256: "b" * 64, ova_sha256: "c" * 64, ova_path: "/rails/storage/images/debian13-2026-w46-2/debian13-2026-w46-2.ova")
    instance("built", ovf_path: image.ova_path)
    instance("handmade", ovf_path: "/Users/me/debian.ova")
    get instances_path
    expect(page.css("tbody td.c-os").map { _1.text.squish }).to eq([ "Debian 13 Image w46-2", "Debian 13" ])
    allow(ImageFamilies).to receive(:[]).and_wrap_original { |original, key| original.call(key)&.with(support_ends: Date.yesterday) }
    get instances_path
    expect(page.css("tbody td.c-os").map { _1.text.squish }).to eq([ "Debian 13 Support ended Image w46-2", "Debian 13 Support ended" ])
  end

  it "offers a row menu behind a disclosure button, never Retire for a protected instance or one no longer in git" do
    vm = instance("web")
    lb = instance("lb", tenant: "legacy/platform", protected: true)
    instance("orphan", in_git: false)
    get instances_path
    menu = ->(name) { page.xpath("//tbody/tr[td[@class='c-name']/a[text()='#{name}']]//td[@class='c-act']") }
    button = menu.("web").at_css("button")
    expect(button.attributes.transform_values(&:value)).to include("aria-expanded" => "false", "aria-label" => "Actions for web", "aria-controls" => "actions_#{vm.id}")
    expect(menu.("web").at_css("ul##{button['aria-controls']}")["hidden"]).not_to be_nil
    expect(menu.("web").css("li a").map { [ _1.text, _1["href"] ] })
      .to eq([ [ "Resize", instance_path(vm, tab: "settings", anchor: "resize_heading") ], [ "Services", instance_path(vm, tab: "services") ],
               [ "Retire", instance_path(vm, tab: "settings", anchor: "retire_heading") ] ])
    expect(menu.("lb").css("li a").map(&:text)).to eq([ "Resize (grow only)", "Services" ])
    expect(menu.("lb").at_css("a")["href"]).to eq(instance_path(lb, tab: "settings", anchor: "resize_heading"))
    expect(menu.("orphan").css("li a").map(&:text)).to eq([ "Resize", "Services" ])
  end
end

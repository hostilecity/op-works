require "rails_helper"

# The Disks screen (VOLUME-DISKS, INSTANCE-DISKS-TAB, FR-7.1, FR-2.3; mockup instance-disks-overview.html): every
# current instance's system disk with its use and fill date, its samples as CSV, the addresses from before the tab, and
# what a Grow of the disk alone checks. The tab's own Grow is instance_disks_spec.rb's.
RSpec.describe "Disks", :signed_in, type: :request do
  let(:values) do
    { "name" => "web-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
      "image_ovf" => "/rails/storage/images/debian13-2026-w47.ova" }
  end
  let!(:web) do
    Instance.create!(tenant: "legacy/fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, guest_grows_disk: true)
  end
  let!(:db) { Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 60) }
  let!(:requested) do
    ChangeRequest.create!(root: "legacy/fleet", title: "Request web-1", state: "applied", files: [ { "write" => values } ], merge_sha: "c" * 40, merged_at: 1.day.ago,
                          guest_grows_disk: true, **ChangeRequest.requested_by(operator))
  end

  before do
    freeze_time
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
  end

  def page = Nokogiri::HTML(response.body)

  def rows = page.css(".tl .tn")

  def instance_of(row) = row.at_css(".c-inst a")&.text

  def row(name) = rows.find { instance_of(_1) == name }

  def sample(name, subject, bytes, days_ago, kind: "filesystem", capacity: 100_000_000_000, tenant: "legacy/fleet")
    SizeSample.create!(tenant:, name:, kind:, subject:, bytes:, capacity: (capacity if kind == "filesystem"), taken_at: days_ago.days.ago)
  end

  def grow(disk_gb, **form) = post grow_disk_instance_path(web), params: { resize_request: { disk_gb: }.merge(form) }

  # DISKS_DUMPS=<folder> saves pages as they render, for the pull request's screenshots.
  def dump(name) = ENV["DISKS_DUMPS"] && File.write(File.join(ENV["DISKS_DUMPS"], "#{name}.html"), response.body)

  it "is as drawn: each disk, its instance, how full it is, when it is full, what it holds and what it needs" do
    [ Tenant.where(legacy: true), Instance, ChangeRequest ].each(&:delete_all)
    %w[shop build payments].each_with_index { |name, i| new_tenant!(name, posture: "public", vlan_id: 2801 + i, subnet: "10.28.192.#{i * 16}/28", root_written: true, interface_identifier: "opt#{i + 1}") }
    vm = ->(name, tenant, disk_gb) { Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", disk_gb:, num_cpus: 2, memory_mb: 4096, observed_at: Time.current) }
    vm.("runner-1", "build", 40)
    vm.("db-1", "shop", 20)
    vm.("ledger-db", "payments", 40)
    volume = ->(name, tenant, size_gb, instance, **more) { Volume.create!(tenant:, name:, path: "volumes/#{instance || "stats-2"}/#{name}.vmdk", instance_name: instance, attached_to: instance, address: "vsphere_virtual_disk.#{name}", observed_at: Time.current, declared_gb: size_gb, recorded_gb: size_gb, real_gb: size_gb, **more) }
    volume.("orders", "shop", 100, "db-1")
    volume.("ledger", "payments", 180, "ledger-db")
    volume.("old-stats", "shop", 50, nil, volumes_file: "stats-2")
    use = lambda do |name, tenant, mount, gb, capacity, from|
      sample(name, mount, from.gigabytes, 60, capacity: capacity.gigabytes, tenant:)
      sample(name, mount, (gb * 1.gigabyte).to_i, 0, capacity: capacity.gigabytes, tenant:)
    end
    use.("runner-1", "build", "/", 37.6, 40, 20)
    use.("db-1", "shop", "/", 7.6, 20, 8)
    use.("db-1", "shop", "/srv/orders", 71, 100, 50)
    use.("ledger-db", "payments", "/", 12, 40, 12)
    use.("ledger-db", "payments", "/srv/ledger", 99, 180, 80)
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    { "runner-1" => [ "build", { "docker" => {} } ], "db-1" => [ "shop", { "docker" => {}, "postgres" => { "data_volume" => "orders" } } ], "ledger-db" => [ "payments", { "postgres" => { "data_volume" => "ledger" } } ] }.each do |name, (tenant, services)|
      InstanceService.create!(tenant:, name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)
    end
    full_on = ->(left, grown) { (60.0 * left / grown).days.from_now.utc } # to the hour: 8.2 days from an evening is the ninth day
    get disks_path
    dump("list")
    expect(rows.map { _1.at_css(".c-data").text.squish }).to eq([ "Docker data root", "Docker data root", "PostgreSQL data directory", "—", "PostgreSQL data directory", "—" ])
    expect(page.css(".cols span").map(&:text)).to eq([ "Disk", "Instance", "Use", "Full by", "Holds" ])
    said = rows.map { |row| %w[.c-disk .c-inst .c-use .c-full .c-act].map { row.at_css(_1).text.squish } }
    expect(said).to eq([
      [ "System disk System, 40 GB, at /", "runner-1 build", "37.6 of 40 GB", full_on.(2.4, 17.6).strftime("%-d %B"), "Grow" ],
      [ "System disk System, 20 GB, at /", "db-1 shop", "7.6 of 20 GB", "Not soon", "" ],
      [ "orders Volume, 100 GB, at /srv/orders", "db-1 shop", "71 of 100 GB", full_on.(29, 21).strftime("%B %Y"), "" ],
      [ "System disk System, 40 GB, at /", "ledger-db payments", "12 of 40 GB", "Not soon", "" ],
      [ "ledger Volume, 180 GB, at /srv/ledger", "ledger-db payments", "99 of 180 GB", full_on.(81, 19).strftime("%B %Y"), "" ],
      [ "old-stats Volume, 50 GB", "Not attached From stats-2, retired", "Not in use", "—", "Attach" ]
    ])
    expect(page.at_css("#disks_total").text).to start_with("430 GB on 6 disks, 227 GB of it used.")
    expect(page.at_css("main").text).not_to match(/Terraform|vSphere|vmdk/)
    InstanceService.delete_all
    get disks_path # nothing listed holds a service's data
    expect([ page.css(".cols span").map(&:text), page.css(".c-data").size, rows.map { _1["class"] }.uniq ]).to eq([ [ "Disk", "Instance", "Use", "Full by" ], 0, [ "tn c-dk bare" ] ])
  end

  it "reads the whole list in the same few queries, however many disks" do
    volume = ->(name, vm, unit) { Volume.create!(tenant: "legacy/fleet", name:, path: "volumes/#{vm.name}/#{name}.vmdk", instance_name: vm.name, attached_to: vm.name, unit_number: unit, address: "vsphere_virtual_disk.#{vm.name}_#{name}", observed_at: Time.current, declared_gb: 10, recorded_gb: 10) }
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get disks_path }
      queries
    end
    [ web, db ].each { sample(_1.name, "/", 85_000_000_000, 0) }
    volume.("a", web, 1)
    get disks_path
    few = count.call
    volume.("b", web, 2)
    volume.("a", db, 1)
    Instance.create!(tenant: "legacy/fleet", name: "app-1", address: "module.app-1", in_git: true, in_state: true)
    expect(count.call).to eq(few)
    expect(rows.size).to eq(6)
  end

  it "is in the main navigation, below Instances" do
    get disks_path
    expect(page.css("nav[aria-label=Main] a").map(&:text).map(&:strip).first(3)).to eq(%w[Overview Instances Disks])
    expect(page.at_css("nav[aria-label=Main] a[aria-current=page]").text.strip).to eq("Disks")
  end

  it "lists each system disk with its size, mount, use and fill date; one not measured yet says so" do
    sample("web-1", "/", 40_000_000_000, 60)
    sample("web-1", "/", 85_000_000_000, 0) # fills in about 20 days
    sample("web-1", "/boot/efi", 1, 0) # neither a system disk nor a volume: only in the CSV
    get disks_path
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(rows.map { instance_of(_1) }).to eq(%w[web-1 db-1]) # the one nearly full first
    expect(%w[.c-disk .c-inst].map { |css| row("web-1").at_css(css).text.squish }).to eq([ "System disk System, 40 GB, at /", "web-1 fleet (Legacy) Legacy" ])
    expect(row("web-1").at_css("svg.ub").then { [ _1["aria-label"], _1.at_css("rect.hot")["width"] ] }).to eq([ "System disk: 85% used", "85.0%" ])
    expect(row("web-1").at_css(".c-use small").text).to eq("79.2 of 93.1 GB")
    expect(row("web-1").at_css(".c-full").then { [ _1["class"], _1.text ] }).to eq([ "ce c-full hot", 20.days.from_now.utc.strftime("%-d %B") ])
    expect(row("web-1").at_css(".ico")["class"]).to eq("ico red")
    expect([ row("db-1").at_css(".ico")["class"], row("db-1").at_css(".c-full").text ]).to eq([ "ico blu", "—" ])
    expect(page.at_css("#disks_total").text).to eq("100 GB on 2 disks, 79.2 GB used on the 1 measured. Measured #{Time.current.utc.strftime('%-d %b %H:%M UTC')}")
    expect(row("db-1").at_css(".c-use").text.squish).to eq("Not measured yet")
    expect(page.text).not_to include("/boot/efi")
  end

  it "says how much is used of a disk not filling soon, and has no CSV before anything is measured" do
    get disks_path
    expect(page.text).to include("Not measured yet")
    expect(page.at_css("a[href*='.csv']")).to be_nil
    sample("db-1", "/", 18_000_000_000, 0, capacity: 40_000_000_000)
    get disks_path
    expect(row("db-1").at_css(".c-use small").text).to eq("16.8 of 37.3 GB")
    expect(row("db-1").at_css("svg.ub rect.on")["width"]).to eq("45.0%")
    SizeSample.update_all(bytes: 32_000_000_000) # nearly full from 80%, as the Disk signal warns
    get disks_path
    expect(row("db-1").at_css("svg.ub rect.hot")["width"]).to eq("80.0%")
    SizeSample.update_all(taken_at: 5.days.ago) # an old reading isn't news
    get disks_path
    expect([ row("db-1").at_css(".c-use small").text, row("db-1").at_css(".ico")["class"], row("db-1").at_css(".c-act").text.squish ]).to eq([ "29.8 of 37.3 GB, 5 days ago", "ico blu", "" ])
  end

  it "says when each is full: a day when it is soon, else a month, and not when there is too little to tell" do
    full_by = lambda do |*samples|
      SizeSample.delete_all
      samples.each { |bytes, days_ago| sample("db-1", "/", bytes, days_ago) }
      get disks_path
      row("db-1").at_css(".c-full").text
    end
    expect(full_by.([ 40_000_000_000, 3 ], [ 50_000_000_000, 0 ])).to eq("—")
    expect(full_by.([ 40_000_000_000, 60 ], [ 40_000_000_000, 0 ])).to eq("Not soon")
    expect(full_by.([ 40_000_000_000, 60 ], [ 40_500_000_000, 0 ])).to eq("Not soon") # in years
    expect(full_by.([ 40_000_000_000, 60 ], [ 60_000_000_000, 0 ])).to eq(120.days.from_now.utc.strftime("%B %Y"))
    expect(full_by.([ 40_000_000_000, 60 ], [ 99_999_999_999, 1 ])).to eq(row("db-1").at_css(".c-full").text)
    expect(full_by.([ 40_000_000_000, 60 ], [ 100_000_000_000, 1 ])).to eq("today")
  end

  it "shows those nearly full alone, as the bell's link does, each with Grow, which opens on its instance's tab" do
    sample("web-1", "/", 90_000_000_000, 0)
    sample("db-1", "/", 20_000_000_000, 0)
    get disks_path
    expect(page.at_css("#show_full").then { [ _1.text.squish, _1["href"], _1["aria-current"] ] }).to eq([ "Nearly full1", disks_path(show: "full"), nil ])
    expect(rows.map { _1.css(".c-act a").pluck("href") }).to eq([ [ instance_path(web, tab: "disks", dialog: "grow") ], [] ])
    get disks_path(show: "full")
    expect(rows.map { instance_of(_1) }).to eq(%w[web-1])
    expect(page.at_css("#show_full").then { [ _1["href"], _1["aria-current"] ] }).to eq([ disks_path, "true" ])
    expect(rows.first.css(".mr a").map(&:text)).to eq([ "Grow", "Open web-1" ])
  end

  it "narrows by a search and by instance" do
    get disks_path(instance: "web-1")
    expect(rows.map { instance_of(_1) }).to eq(%w[web-1])
    expect(page.at_css("#disk_instance option[selected]")["value"]).to eq("web-1")
    get disks_path(q: "DB")
    expect(rows.map { instance_of(_1) }).to eq(%w[db-1])
    get disks_path(q: "system disk")
    expect(rows.size).to eq(2)
    get disks_path(q: "nothing-like-it", instance: "gone")
    expect(page.at_css("#disk_instance option[selected]")["value"]).to eq("")
    expect(page.at_css("#no_disks").text.squish).to eq("Nothing matchesShow all")
    Instance.delete_all
    get disks_path
    expect(page.at_css("#no_disks strong").text).to eq("No disks yet")
  end

  it "downloads the listed instances' samples as CSV, each by its own tenant and name, with both named and other filesystems kept" do
    Instance.create!(tenant: "legacy/homealert", name: "app-1", address: "module.app-1", in_git: true, in_state: true)
    sample("app-1", "/", 2, 1, tenant: "legacy/homealert")
    sample("db-1", "/", 9, 1, tenant: "legacy/homealert") # a listed tenant and a listed name, but no instance of the two
    sample("web-1", "/", 7, 1)
    sample("web-1", "/boot/efi", 1, 1)
    sample("web-1", "=HYPERLINK(1)", 3, 1, kind: "database")
    sample("db-1", "/", 5, 1)
    sample("db-1", "/", 6, 100) # outside the window
    get disks_path(format: :csv)
    expect(response.media_type).to eq("text/csv")
    expect(response.headers["Content-Disposition"]).to include("sizes.csv")
    lines = response.body.lines(chomp: true)
    expect(lines.first).to eq("tenant,instance,taken_at,kind,subject,bytes,capacity")
    expect(lines.drop(1).map { _1.split(",").values_at(0, 1, 3, 4, 5) }).to eq([ %w[legacy/homealert app-1 filesystem / 2], %w[legacy/fleet db-1 filesystem / 5],
                                                                               [ "legacy/fleet", "web-1", "database", "'=HYPERLINK(1)", "3" ], %w[legacy/fleet web-1 filesystem / 7],
                                                                               %w[legacy/fleet web-1 filesystem /boot/efi 1] ])
    get disks_path(format: :csv, instance: "db-1")
    expect(response.headers["Content-Disposition"]).to include("db-1-sizes.csv")
    expect(response.body.lines.size).to eq(2)
  end

  it "opens an instance's Disks tab from each of its disks, and has no button for one that needs nothing" do
    get disks_path
    expect(row("web-1").at_css(".hit").then { [ _1["href"], _1["aria-label"] ] }).to eq([ instance_path(web, tab: "disks"), "System disk on web-1" ])
    expect(page.css(".tl .c-act a, .tl .tn button, #add_volume")).to be_empty
  end

  # Bookmarks, and links in emails and notes, from before the tab.
  it "sends an address that opened an attached disk's dialog to its instance's tab" do
    get disks_path(instance: "web-1", grow: "web-1")
    expect(response).to redirect_to(instance_path(web, tab: "disks", dialog: "grow"))
    get disks_path(grow: "web-1", q: "nothing like it")
    expect(response).to redirect_to(instance_path(web, tab: "disks", dialog: "grow"))
    get disks_path(add: 1, instance: "web-1")
    expect(response).to redirect_to(instance_path(web, tab: "disks", dialog: "add"))
    get disks_path(add: 1)
    expect(response).to redirect_to(disks_path)
    expect(flash[:notice]).to eq("Choose an instance: a volume is added on its Disks tab.")
    get disks_path(grow: "nobody")
    expect(response).to have_http_status(:ok)
    expect(page.at_css("main dialog")).to be_nil
  end

  it "grows a system disk through a resize's pull request: the file's other values as they are (FR-2.3)" do
    grow("60")
    change = ChangeRequest.order(:id).last
    expect(response).to redirect_to(change_request_path(change))
    expect(change).to have_attributes(kind: "resize", title: "Grow web-1's system disk in fleet (Legacy) to 60 GB", state: "proposing")
    expect(change.files).to eq([ { "write" => values.merge("disk_gb" => 60) } ])
    expect(Run.order(:id).last).to have_attributes(job_type: "propose")
  end

  it "keeps the file's vCPU and memory even when vSphere's differ, and needs no power-off" do
    web.update!(memory_mb: 3000) # not a whole GB: a resize form couldn't keep it
    form = ResizeRequest.new(instance: web, disk_only: true, disk_gb: 50)
    expect(form).to be_valid
    expect(form.power_off?).to be(false)
    expect(form.submit!(actor: operator).files.sole["write"]).to include("num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 50)
  end

  it "checks the host's capacity for an instance whose memory isn't a whole GB: refused past the host, warned past 80%" do
    web.update!(memory_mb: 3000)
    grow("5000")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("main dialog").text).to include("Disk would need")
    grow("440")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("main dialog").text).to include("Grow anyway, past 80% of the host")
    expect(ChangeRequest.count).to eq(1)
  end

  it "refuses a grow whose capacity couldn't be checked, never letting it through" do
    form = ResizeRequest.new(instance: web, disk_only: true, disk_gb: 50)
    allow(form).to receive(:capacity_result).and_return(nil)
    expect(form).not_to be_valid
    expect(form.errors[:base]).to eq([ "The host's capacity couldn't be checked: refresh, then grow." ])
  end

  it "links each instance's Disk signal and its status on Instances to its Disks tab, in every state" do
    get instance_path(web)
    expect(page.at_css("#health_disks .hit")["href"]).to eq(instance_path(web, tab: "disks"))
    sample("web-1", "/", 99_000_000_000, 0)
    get instances_path
    expect(page.css("a.stt").map { _1["href"] }).to eq([ instance_path(web, tab: "disks") ])
    get instance_path(web)
    expect(page.at_css("#health_disks .hit")["href"]).to eq(instance_path(web, tab: "disks"))
  end

  it "says nothing of a filesystem other than the root, however full (owner, 2026-12-19)" do
    sample("db-1", "/", 10_000_000_000, 0)
    sample("db-1", "/boot/efi", 99_000_000_000, 0)
    sample("db-1", "/var", 50_000_000_000, 60)
    sample("db-1", "/var", 95_000_000_000, 0)
    get instances_path
    expect(page.css("a.stt")).to be_empty
    get disks_path(format: :csv, instance: "db-1")
    expect(response.body).to include(",/var,", ",/boot/efi,") # kept in the CSV
  end
end

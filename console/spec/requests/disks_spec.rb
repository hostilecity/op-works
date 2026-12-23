require "rails_helper"

# The Disks screen (VOLUME-DISKS, FR-7.1, FR-2.3; mockups disks.html, disks-dialogs.html, disks-states.html): every
# current instance's system disk with its use and fill date, its samples as CSV, and Grow, a resize of the disk alone.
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

  def rows = page.css(".disk-table tbody tr")

  def row(name) = rows.find { _1.at_css(".c-inst")&.text == name }

  def sample(name, subject, bytes, days_ago, kind: "filesystem", capacity: 100_000_000_000, tenant: "legacy/fleet")
    SizeSample.create!(tenant:, name:, kind:, subject:, bytes:, capacity: (capacity if kind == "filesystem"), taken_at: days_ago.days.ago)
  end

  def grow(disk_gb, **form) = post grow_disk_path(web), params: { resize_request: { disk_gb: }.merge(form) }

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
    expect(rows.map { _1.at_css(".c-inst").text }).to eq(%w[db-1 web-1])
    expect(row("web-1").css("td").map { _1.text.squish }.first(4)).to eq([ "System disk, System", "web-1", "40 GB", "/" ])
    expect(row("web-1").at_css(".disk-bar")["aria-label"]).to eq("85% used")
    expect(row("web-1").at_css(".disk-bar rect.fill-fail")["width"]).to eq("85%")
    expect(row("web-1").at_css(".c-use").text).to include("85% · Fills by #{20.days.from_now.utc.to_date.to_fs(:long)}")
    expect(row("db-1").at_css(".c-use").text).to eq("Not measured yet")
    expect(page.text).not_to include("/boot/efi")
    expect(page.text).to include("Measured #{Time.current.utc.strftime('%-d %b %H:%M UTC')}")
  end

  it "says how much is used of a disk not filling soon, and has no CSV before anything is measured" do
    get disks_path
    expect(page.text).to include("Not measured yet")
    expect(page.at_css("a[href*='.csv']")).to be_nil
    sample("db-1", "/", 18_000_000_000, 0, capacity: 40_000_000_000)
    get disks_path
    expect(row("db-1").at_css(".c-use").text).to include("45% · 16.8 GB of 37.3 GB")
    expect(row("db-1").at_css(".disk-bar rect.fill-primary")["width"]).to eq("45%")
  end

  it "narrows by a search and by instance, as the Disk signal links it" do
    get disks_path(instance: "web-1")
    expect(rows.map { _1.at_css(".c-inst").text }).to eq(%w[web-1])
    expect(page.at_css("#disk_instance option[selected]")["value"]).to eq("web-1")
    get disks_path(q: "DB")
    expect(rows.map { _1.at_css(".c-inst").text }).to eq(%w[db-1])
    get disks_path(q: "system disk")
    expect(rows.size).to eq(2)
    get disks_path(q: "nothing-like-it", instance: "gone")
    expect(page.at_css("#disk_instance option[selected]")["value"]).to eq("")
    expect(rows.sole.text).to include("No disks match.")
    Instance.delete_all
    get disks_path
    expect(rows.sole.text).to include("No instances yet.")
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

  it "opens Grow's dialog over the list, keeping the filters to close back to" do
    get disks_path(instance: "web-1", grow: "web-1")
    dialog = page.at_css("dialog#grow_dialog")
    expect(dialog.at_css("h2").text).to eq("Grow web-1's system disk")
    expect(dialog.text).to include("web-1's system disk, now 40 GB.", "Opens a pull request", "The guest grows its filesystem by itself")
    expect(dialog.at_css("input#resize_request_disk_gb")["min"]).to eq("41")
    expect(dialog["data-drawer-close-url-value"]).to eq(disks_path(instance: "web-1"))
    get disks_path(grow: "nobody")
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

  it "refuses a size that isn't larger, a bad number, and one past the host's capacity, showing the dialog again" do
    post grow_disk_path(web), params: { resize_request: { disk_gb: "40" }, q: "web", instance: "web-1" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(rows.map { _1.at_css(".c-inst").text }).to eq(%w[web-1]) # the list's filters kept
    expect(page.css("dialog#grow_dialog input[type=hidden]").to_h { [ _1["name"], _1["value"] ] }).to include("q" => "web", "instance" => "web-1")
    expect(page.at_css("dialog#grow_dialog a.btn-outline")["href"]).to eq(disks_path(q: "web", instance: "web-1"))
    expect(page.at_css("dialog#grow_dialog #resize_request_disk_gb_error").text).to eq("Disk must be more than 40 GB: a disk can grow, never shrink")
    expect(page.at_css("input#resize_request_disk_gb")["aria-invalid"]).to eq("true")
    grow("")
    expect(page.text).to include("Disk is required")
    grow("1.5")
    expect(page.text).to include("Disk must be a whole number")
    grow("600")
    expect(page.text).to include("Disk would need")
    grow("440")
    expect(page.text).to include("Grow anyway, past 80% of the host")
    expect(ChangeRequest.count).to eq(1)
    grow("440", accept_warning: "1")
    expect(ChangeRequest.order(:id).last.title).to include("to 440 GB")
  end

  it "says why it can't grow in place of the field, and points an image that doesn't grow its filesystem to the runbook" do
    open = ChangeRequest.propose!(root: "legacy/fleet", title: "Resize", files: [ { "write" => values.merge("num_cpus" => 4) } ], actor: operator, kind: "resize")
    get disks_path(grow: "web-1")
    expect(page.at_css("main dialog").text).to include("Can't grow it here", "already has a change waiting (##{open.id})")
    db.update!(memory_mb: nil)
    expect(ResizeRequest.new(instance: db, disk_only: true).refusal).to eq("Its size isn't known yet: refresh, then grow.") # grow, not resize
    expect(page.at_css("main dialog button[type=submit]")).to be_nil
    grow("60")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("main dialog").text).to include("Can't grow it here")
    open.update!(state: "rejected")
    web.update!(guest_grows_disk: false)
    get disks_path(grow: "web-1")
    expect(page.at_css("main dialog").text).to include("follow the README's disk-resize runbook")
  end

  it "links each instance's Disk signal, disk chip and bell item to Disks filtered to it, in every state" do
    get instance_path(web)
    expect(page.css(".signal-rail a").last["href"]).to eq(disks_path(instance: "web-1"))
    sample("web-1", "/", 99_000_000_000, 0)
    get instances_path
    expect(page.css("a.attention-chip").map { _1["href"] }).to eq([ disks_path(instance: "web-1") ])
    get instance_path(web)
    expect(page.css(".signal-rail a").last["href"]).to eq(disks_path(instance: "web-1"))
  end

  it "gives no chip for a filesystem other than the root, however full (owner, 2026-12-19)" do
    sample("db-1", "/", 10_000_000_000, 0)
    sample("db-1", "/boot/efi", 99_000_000_000, 0)
    sample("db-1", "/var", 50_000_000_000, 60)
    sample("db-1", "/var", 95_000_000_000, 0)
    get instances_path
    expect(page.css("a.attention-chip")).to be_empty
    get disks_path(format: :csv, instance: "db-1")
    expect(response.body).to include(",/var,", ",/boot/efi,") # kept in the CSV
  end
end

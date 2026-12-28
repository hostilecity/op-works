require "rails_helper"

# An instance's Disks tab (INSTANCE-DISKS-TAB, FR-7.1, FR-2.3; mockups instance-disks*.html): a card per disk with its use
# and its button or why not, one status line while a change is under way or once it failed, and the dialogs, each opening
# the change it always has. The requests' own refusals are disks_volumes_spec.rb's and disks_grow_delete_spec.rb's.
#
# DISKS_DUMPS=<folder> saves each page as it renders, for the pull request's screenshots.
RSpec.describe "Disks tab", :signed_in, type: :request do
  let(:base) do
    { "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "network" => "tenant",
      "image_ovf" => "/rails/storage/images/debian13-2026-w47.ova" }
  end
  let(:data) { { "name" => "data", "size_gb" => 100, "unit" => 1, "path" => "volumes/db-1/data.vmdk" } }
  let(:logs) { { "name" => "logs", "size_gb" => 10, "unit" => 2, "path" => "volumes/db-1/logs.vmdk" } }
  let(:db_values) { base.merge("name" => "db-1", "disk_uuid" => true, "volumes" => [ data, logs ]) }
  let(:web_values) { base.merge("name" => "web-1") }
  let!(:shop) { new_tenant!("shop", posture: "public", root_written: true, interface_identifier: "opt8") }
  let!(:db) { instance!("db-1", db_values, disk_count: 3, ipv4: "10.28.16.5") }
  let!(:web) { instance!("web-1", web_values, ipv4: "10.28.16.6") }
  let!(:db_data) { volume!("data", data["path"], instance: "db-1", gb: 100) }
  let!(:db_logs) { volume!("logs", logs["path"], instance: "db-1", gb: 10) }

  before do
    freeze_time # one check measures every disk at once
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant: "shop", name: "db-1", state: "generated", services: { "docker" => {}, "postgres" => { "data_volume" => "data" } }, commit_sha: "a" * 40, synced_at: Time.current)
  end

  # No card or dialog names a mechanism (screen principles; owner, 2026-12-21).
  after do
    shown = response&.media_type == "text/html" ? page.css(".disk-cards, dialog#disk_dialog").map(&:text).join(" ") : ""
    expect(shown).not_to match(/pull request|\bplan\b|\bapply\b|\bapplied\b|\bADR\b|\.tf\b|tf-config|worker/i)
  end

  def instance!(name, values, disk_count: 1, **attributes)
    ChangeRequest.create!(root: "shop", title: "Request #{name}", state: "applied", files: [ { "write" => values } ], merge_sha: "c" * 40, merged_at: 1.day.ago, guest_grows_disk: true,
                          **ChangeRequest.requested_by(operator))
    Instance.create!(tenant: "shop", name:, address: "module.#{name}", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on", guest_id: "debian11_64Guest",
                     os: "Debian 13", dns_name: "#{name}-vm.example.net", network: "tenant", disk_count:, guest_grows_disk: true, observed_at: Time.current, **attributes)
  end

  def volume!(name, path, instance: nil, file: nil, gb: 50, tenant: "shop")
    Volume.create!(tenant:, address: "vsphere_virtual_disk.#{path.split('/')[1]}_#{name}", path:, name:, instance_name: instance, attached_to: instance, volumes_file: file,
                   observed_at: Time.current, declared_gb: gb, recorded_gb: gb, real_gb: gb)
  end

  def sample!(name, subject, used, of, days_ago: 0)
    SizeSample.create!(tenant: "shop", name:, kind: "filesystem", subject:, bytes: (used * 1.gigabyte).to_i, capacity: of.gigabytes, taken_at: days_ago.days.ago)
  end

  def measured!
    sample!("db-1", "/", 18, 40)
    sample!("db-1", "/srv/data", 41, 100, days_ago: 60)
    sample!("db-1", "/srv/data", 85, 100)
    sample!("db-1", "/srv/logs", 0.3, 10)
  end

  def page = Nokogiri::HTML(response.body)

  def dialog = page.at_css("dialog#disk_dialog")

  def text(css) = page.at_css(css)&.text&.squish

  def tab(instance = db, **params) = get(instance_path(instance, tab: "disks", **params))

  def buttons = page.css(".disk-cards a.bo, .disk-cards a.bs, .disk-cards button").map { _1["id"] || _1.text.squish }

  def open!(kind, instance, write, more = [], **attributes)
    ChangeRequest.create!(root: "shop", title: "#{kind} on #{instance.name}", kind:, files: [ { "write" => write }, *more ], **{ state: "proposing", approved_plan_hash: ("f" * 64 if attributes[:state] == "applying") }.merge(attributes), **ChangeRequest.requested_by(operator))
  end

  def grow!(gb, **attributes) = open!("volume_grow", db, db_values.merge("volumes" => [ data.merge("size_gb" => gb), logs ]), volume_path: data["path"], **attributes)

  def dump(name)
    return unless ENV["DISKS_DUMPS"]

    FileUtils.mkdir_p(ENV["DISKS_DUMPS"])
    File.write(File.join(ENV["DISKS_DUMPS"], "#{name}.html"), response.body)
  end

  def console_vm!(name) = allow(Rails.configuration.x).to(receive(:console).and_return(Rails.configuration.x.console.merge(console_vm: { tenant: "shop", name: })))

  describe "the cards" do
    it "shows the system disk first, then each volume: size, mount, use, the services with data on it, and Grow" do
      measured!
      tab
      dump("tab")
      expect(page.css(".tabs a").map(&:text).last(2)).to eq([ "Disks, 1 needs you", "Settings" ])
      expect(page.at_css(".tabs [aria-current=page]").text).to start_with("Disks")
      expect(page.css(".disk-card h2").map(&:text)).to eq([ "System disk", "data", "logs" ])
      expect(text("#system_disk")).to eq("System disk 40 GB, at / 18 of 40 GB Grow Docker's data")
      expect(text("#volume_#{db_data.id}")).to start_with("data 100 GB, at /srv/data 85 of 100 GB Fills by ")
      expect(page.at_css("#volume_#{db_data.id} rect.hot")).to be_present
      expect(text("#volume_#{db_logs.id}")).to eq("logs 10 GB, at /srv/logs 307 MB of 10 GB Grow Detach")
      expect(buttons).to eq([ "add_volume", "grow_system_disk", "grow_volume_#{db_data.id}", "move_postgres", "grow_volume_#{db_logs.id}", "detach_volume_#{db_logs.id}" ])
      expect(page.at_css("#grow_volume_#{db_logs.id}").then { [ _1["href"], _1["aria-label"] ] }).to eq([ instance_path(db, tab: "disks", dialog: "grow", volume: db_logs.id), "Grow logs" ])
      expect(text(".disk-cards-head")).to start_with("Measured ")
      expect(response.headers["Cache-Control"]).to include("no-store")
      volume!("cache", "volumes/web-old/cache.vmdk", file: "web-old", gb: 20)
      get disks_path
      dump("overview")
    end

    it "has the system disk alone, red from 80%, and says when nothing is measured" do
      tab(web)
      dump("unmeasured")
      expect(text(".disk-cards-head")).to eq("Not measured yet Add volume")
      expect(page.css(".disk-card").map { _1.text.squish }).to eq([ "System disk 40 GB, at / Not measured yet Grow" ])
      sample!("web-1", "/", 34, 40)
      tab(web)
      dump("one")
      expect(text("#system_disk .disk-card-use")).to eq("34 of 40 GB")
      expect(page.at_css("#system_disk rect.hot")).to be_present
      web.update!(disk_gb: nil)
      tab(web)
      expect(text("#system_disk")).to include("Size unknown")
    end

    it "offers Attach volume only while its tenant has an unattached one that no open change has" do
      volume!("cache", "volumes/web-old/cache.vmdk", file: "web-old", gb: 20)
      volume!("other", "volumes/app-1/other.vmdk", file: "app-1", tenant: "legacy/fleet")
      tab(web)
      expect(buttons.first(2)).to eq(%w[attach_volume add_volume])
      open!("volume_attach", db, db_values.merge("volumes" => [ data, logs, { "name" => "cache", "size_gb" => 20, "unit" => 3, "path" => "volumes/web-old/cache.vmdk" } ]),
            [ { "volumes" => { "name" => "web-old", "volumes" => [] } } ])
      tab(web)
      expect(buttons.first).to eq("add_volume")
    end

    it "keeps the note when Terraform's state has another size" do
      db_data.update!(recorded_gb: 120)
      tab
      expect(text("#volume_#{db_data.id}_stale")).to eq("State says 120 GB")
    end
  end

  describe "a change under way" do
    it "is one status line on its disk, and every button waits for it, said once" do
      measured!
      change = grow!(200)
      state = -> { tab.then { text("#volume_#{db_data.id}_state") } }
      expect(state.()).to eq("Growing to 200 GB… getting ready Details")
      expect(page.css("turbo-cable-stream-source").size).to eq(3) # the instance's, the runs', and the change's own steps
      change.update!(state: "applying", approved_plan_hash: "f" * 64)
      expect(state.()).to eq("Growing to 200 GB… Details")
      dump("growing")
      expect(page.at_css("#volume_#{db_data.id}_state a")["href"]).to eq(change_request_path(change))
      expect(buttons).to be_empty
      expect(page.css(".disk-cards .act-why").map { [ _1["id"], _1.text ] }).to eq([ [ "disks_blocked", "Finish the open change first" ], [ "move_postgres_blocked", "Finish the open change first" ] ])
      expect(page.at_css("#disks_blocked a")["href"]).to eq(change_request_path(change))
      change.update!(state: "waiting_for_approval")
      expect(state.()).to eq("Grow to 200 GB is ready for your approval Review")
      dump("waiting")
    end

    it "gives a volume being added or attached a card, and says what the system disk and a Delete do" do
      add = open!("volume_add", web, web_values.merge("disk_uuid" => true, "volumes" => [ { "name" => "uploads", "size_gb" => 20, "unit" => 1, "path" => "volumes/web-1/uploads.vmdk" } ]), state: "applying")
      tab(web)
      dump("adding")
      expect(text("#volume_new_uploads")).to eq("uploads 20 GB, at /srv/uploads Not there yet Adding… Details")
      add.update!(state: "waiting_for_approval")
      tab(web)
      expect(text("#volume_new_uploads_state")).to eq("Adding it is ready for your approval Review")
      add.update!(state: "rejected")
      attach = open!("volume_attach", web, web_values.merge("disk_uuid" => true, "volumes" => [ { "name" => "cache", "size_gb" => 20, "unit" => 1, "path" => "volumes/web-old/cache.vmdk" } ]),
                     [ { "volumes" => { "name" => "web-old", "volumes" => [] } } ], state: "applying")
      tab(web)
      expect(text("#volume_new_cache_state")).to eq("Attaching… Details")
      attach.update!(state: "rejected")
      grown = open!("resize", web, web_values.merge("disk_gb" => 60), title: "Grow web-1's system disk in shop to 60 GB", state: "applying")
      tab(web)
      expect(text("#system_disk_state")).to eq("Growing to 60 GB… Details")
      grown.update!(state: "rejected")
      open!("resize", web, web_values.merge("num_cpus" => 4), title: "Resize web-1", state: "applying") # the Size card's
      tab(web)
      expect(page.at_css("#system_disk_state")).to be_nil
      expect(text("#disks_blocked")).to eq("Finish the open change first")
      # One opened before an attached volume's Delete was refused.
      open!("volume_delete", db, db_values.merge("volumes" => [ data ]), volume_path: logs["path"], state: "applying")
      tab
      expect(text("#volume_#{db_logs.id}_state")).to eq("Deleting… Details")
    end
  end

  describe "a change that failed" do
    it "says what state it left the disk in, with Retry from what was asked when nothing was changed" do
      change = grow!(200, state: "failed", failure: "no")
      tab
      dump("failed")
      expect(text("#volume_#{db_data.id}_state")).to eq("The grow failed. data was not changed. Details Retry")
      expect(page.css("#volume_#{db_data.id} a.bs:not(#move_postgres)").map(&:text)).to eq([ "Retry" ]) # in Grow's place
      lost = Run.create!(job_type: "propose", state: "failed", failure_reason: "not_queued", root: change.root, parameters: { "root" => change.root, "change_request" => change.id }, **Run.starter_columns(operator))
      tab
      expect(text("#volume_#{db_data.id}_state")).to eq("The console lost track of the grow: it may be done already. Details Retry")
      lost.destroy!
      tab(volume: db_data.id, dialog: "grow")
      expect(dialog.at_css("#volume_change_request_size_gb")["value"]).to eq("200")
      change.update!(merge_sha: "d" * 40, merged_at: Time.current, needs_power_off: true, volume_powered_off_at: Time.current)
      tab
      expect(text("#volume_#{db_data.id}_state")).to eq("The grow failed, and db-1 may be off. Details")
      expect(text("#disks_blocked")).to eq("Finish the open change first")
      change.update!(volume_powered_off_at: nil) # the worker turned it on again
      tab
      expect(text("#volume_#{db_data.id}_state")).to eq("The grow didn't finish. Details")
      change.update!(state: "applied")
      tab
      expect(page.at_css("#volume_#{db_data.id}_state")).to be_nil

      open!("resize", web, web_values.merge("disk_gb" => 60), title: "Grow web-1's system disk in shop to 60 GB", state: "failed", failure: "no")
      tab(web)
      expect(text("#system_disk_state")).to eq("The grow failed. The disk was not changed. Details Retry")
      tab(web, dialog: "grow")
      expect(dialog.at_css("#resize_request_disk_gb")["value"]).to eq("60")
    end

    it "leaves out a failed Grow of an earlier instance's of the same name" do
      grow!(200, state: "failed", failure: "no")
      tab
      expect(page.at_css("#volume_#{db_data.id}_state")).to be_present
      open!("request", db, db_values, state: "applied", merge_sha: "d" * 40, merged_at: Time.current)
      tab
      expect(page.at_css("#volume_#{db_data.id}_state")).to be_nil
      expect(buttons).to include("grow_volume_#{db_data.id}")
    end

    it "offers Grow filesystem while anything but a volume's change or a rebuild is open, as the worker takes it" do
      grow!(100, state: "applied", merge_sha: "d" * 40, merged_at: Time.current, filesystem_ungrown_at: Time.current)
      button = -> { tab.then { page.at_css("#grow_filesystem_#{db_data.id}") } }
      resize = open!("resize", db, db_values.merge("num_cpus" => 4), title: "Resize db-1")
      expect(button.()).to be_present
      expect(text("#disks_blocked")).to eq("Finish the open change first")
      resize.update!(state: "rejected")
      { "volume_add" => db_values, "rebuild" => db_values.merge("rebuild" => "900001") }.each.with_index(900_000) do |(kind, write), id|
        change = open!(kind, db, write, id:)
        expect(button.()).to be_nil, kind
        post mount_volumes_path(db)
        expect(flash[:alert]).to include("Change ##{change.id}"), kind
        change.update!(state: "rejected")
      end
      expect(button.()).to be_present
    end

    it "says an Add or an Attach failed above the cards, where there is no disk to say it on" do
      open!("volume_add", web, web_values.merge("disk_uuid" => true, "volumes" => [ { "name" => "uploads", "size_gb" => 20, "unit" => 1, "path" => "volumes/web-1/uploads.vmdk" } ]), state: "failed", failure: "no")
      tab(web)
      dump("add-failed")
      expect(text("#add_failed")).to eq("Adding uploads failed. Nothing was added. Details Retry")
      tab(web, dialog: "add")
      expect(dialog.css("input[type=text], input[type=number]").map { _1["value"] }).to eq(%w[uploads 20])
      attach = open!("volume_attach", web, web_values.merge("disk_uuid" => true, "volumes" => [ { "name" => "cache", "size_gb" => 20, "unit" => 1, "path" => "volumes/web-old/cache.vmdk" } ]),
                     [ { "volumes" => { "name" => "web-old", "volumes" => [] } } ], state: "failed", failure: "no")
      tab(web)
      expect(text("#add_failed")).to eq("Attaching cache failed. Nothing was attached. Details") # and the volume is gone
      lost = Run.create!(job_type: "propose", state: "failed", failure_reason: "not_queued", root: attach.root, parameters: { "root" => attach.root, "change_request" => attach.id }, **Run.starter_columns(operator))
      tab(web)
      expect(text("#add_failed")).to eq("The console lost track of attaching cache: it may be done already. Details")
      lost.destroy!
      cache = volume!("cache", "volumes/web-old/cache.vmdk", file: "web-old", gb: 20)
      volume!("data", "volumes/web-old/data.vmdk", file: "web-old")
      tab(web)
      expect(page.at_css("#retry_add")["href"]).to eq(instance_path(web, tab: "disks", dialog: "attach"))
      tab(web, dialog: "attach")
      expect(dialog.at_css("option[selected]")["value"]).to eq(cache.id.to_s)
      attach.update!(state: "applied", merge_sha: "d" * 40, merged_at: Time.current)
      tab(web)
      expect(page.at_css("#add_failed")).to be_nil
    end
  end

  describe "what can't be done" do
    it "says it once when the instance can't be changed, and opens no dialog" do
      { { in_state: false } => "Not created yet", { disk_gb: nil } => "Refresh first: its size isn't known yet" }.each do |now, words|
        was = web.attributes.slice(*now.keys.map(&:to_s))
        web.update!(now)
        tab(web, dialog: "grow")
        expect(page.css(".disk-cards .act-why").map(&:text)).to eq([ words ])
        expect(buttons).to be_empty
        expect(dialog).to be_nil
        web.update!(was)
      end
      ChangeRequest.where(target_path: web.instance_file).delete_all
      tab(web)
      dump("by-hand")
      expect(text("#disks_blocked")).to eq("Managed by hand: can't be changed here")
    end

    it "says why no volume can be added, and still grows its disks" do
      { { disk_count: nil } => "Refresh first: its disks aren't read yet", { disk_count: 4 } => "Has disks the console doesn't manage" }.each do |now, words|
        db.update!(now)
        %w[add attach].each { tab(dialog: _1).then { expect(dialog).to be_nil } }
        expect(text("#disks_blocked")).to eq(words)
        expect(buttons).to include("grow_system_disk")
      end
      db.update!(disk_count: 15)
      full = Generated::InstanceFile::VOLUME_UNITS.map { |unit| { "name" => "v#{unit}", "size_gb" => 1, "unit" => unit, "path" => "volumes/db-1/v#{unit}.vmdk" } }
      ChangeRequest.where(target_path: db.instance_file).update_all(files: [ { "write" => db_values.merge("volumes" => full) } ])
      tab
      expect(text("#disks_blocked")).to eq("No room for another volume")
    end

    it "says a volume on the console's own instance can't be grown, nor its first added; its system disk can" do
      console_vm!("db-1")
      tab
      dump("console")
      expect(text("#grow_volume_#{db_logs.id}_blocked")).to eq("Runs the console")
      expect(buttons).to eq(%w[add_volume grow_system_disk])
      tab(dialog: "grow", volume: db_logs.id)
      expect(dialog).to be_nil
      console_vm!("web-1")
      tab(web)
      expect(text("#disks_blocked")).to eq("Runs the console")
    end

    it "asks for a refresh when its file doesn't declare a volume yet" do
      extra = volume!("extra", "volumes/db-1/extra.vmdk", instance: "db-1")
      tab
      expect(text("#grow_volume_#{extra.id}_blocked")).to eq("Refresh first")
    end
  end

  # SYSTEM-DISK-GROW (owner, 2026-12-23): "fully automated by the console".
  describe "the system disk's filesystem" do
    def disk!(**found) = db.update!(system_disk: { "layout" => "last", "unused" => 0, "why" => nil, "read_at" => Time.current.iso8601(6) }.merge(found.stringify_keys))

    def grow_run!(state, **attributes)
      Run.create!(job_type: "system_disk", root: "shop", parameters: { "tenant" => "shop", "instance" => "db-1" }, state:, failure_reason: ("exit_status" if state == "failed"),
                  started_at: Time.current, finished_at: (Time.current if state != "running"), **Run.starter_columns(operator), **attributes)
    end

    def line = text("#system_disk_filesystem")

    it "says when it is being grown, when that failed, and nothing once it is done" do
      measured!
      run = grow_run!("running")
      tab
      dump("filesystem-growing")
      expect(line).to eq("Growing its filesystem… Details")
      expect(page.at_css("#system_disk_filesystem a")["href"]).to eq(run_path(run))
      expect(page.at_css("turbo-cable-stream-source")).to be_present # it follows the run
      run.update!(state: "failed", failure_reason: "exit_status", finished_at: Time.current)
      disk!(unused: 20.gigabytes)
      tab
      dump("filesystem-failed")
      expect(line).to eq("Filesystem not grown. Details Retry")
      expect(page.at_css("#grow_filesystem_system").ancestors("form").first["action"]).to eq(grow_filesystem_instance_path(db))
      expect(buttons).to include("grow_system_disk")
      grow_run!("succeeded")
      disk!
      tab
      expect(line).to be_nil
    end

    it "no longer says that it failed once a later look found the whole disk in use" do
      grow_run!("failed")
      disk!(read_at: 1.hour.ago.iso8601(6))
      tab
      expect(line).to start_with("Filesystem not grown.")
      disk!(read_at: 1.hour.from_now.iso8601(6))
      tab
      expect(line).to be_nil
    end

    it "says nothing of a run from before a rebuild" do
      grow_run!("failed")
      ChangeRequest.where(target_path: db.instance_file).update_all(kind: "rebuild", merged_at: 1.minute.from_now)
      tab
      expect(line).to be_nil
    end

    it "offers the space a disk grown before has, not a sliver of it, and only while the instance is on" do
      measured!
      disk!(unused: 20.gigabytes)
      tab
      dump("filesystem-room")
      expect(line).to eq("More space to use since it grew Grow filesystem")
      post grow_filesystem_instance_path(db)
      run = Run.order(:id).last
      expect(run).to have_attributes(job_type: "system_disk", parameters: { "tenant" => "shop", "instance" => "db-1", "keep_swap" => true })
      expect(response).to redirect_to(instance_path(db, tab: "disks"))
      expect(flash[:notice]).to eq("Growing db-1's filesystem.")
      post grow_filesystem_instance_path(db)
      expect(flash[:alert]).to eq("db-1's filesystem is already being grown.")
      run.destroy!
      db.update!(power_state: "off")
      tab
      expect(line).to eq("More space to use once db-1 is on")
      db.update!(power_state: "on")
      disk!(unused: 900.megabytes)
      tab
      expect(line).to be_nil
    end

    it "says in Grow's place why it can't be grown, before it is asked for, and refuses a form sent all the same" do
      measured!
      disk!(why: "partition sda2 is in the way")
      tab
      dump("filesystem-refused")
      expect(text("#grow_system_disk_blocked")).to eq("Can't grow: partition sda2 is in the way")
      expect(buttons).not_to include("grow_system_disk")
      expect(buttons).to include("grow_volume_#{db_data.id}")
      tab(dialog: "grow")
      expect(dialog).to be_nil
      expect { post grow_disk_instance_path(db), params: { resize_request: { disk_gb: "60" } } }.not_to change(ChangeRequest, :count)
      expect(text("#disk_problems")).to eq("Can't grow: partition sda2 is in the way.")
    end

    it "says before it is asked for, on its change and beside Grow filesystem, that its swap moves" do
      measured!
      moves = "Its swap partition becomes a swap file"
      disk!(layout: "swap")
      tab(dialog: "grow")
      dump("dialog-grow-swap")
      expect(text("#disk_swap")).to eq("#{moves}.")
      post grow_disk_instance_path(db), params: { resize_request: { disk_gb: "60" } }
      change = ChangeRequest.order(:id).last
      expect(change.moves_swap).to be(true)
      change.update_columns(state: "waiting_for_approval", plan_hash: "f" * 64)
      get change_request_path(change)
      expect(text("#moves_swap")).to eq("#{moves}.")
      change.update_columns(plan_summary: { "rows" => [], "also" => [], "effects" => [], "complete" => false, "nothing" => false, "destroys" => false, "power_off" => [], "log" => false, "plan_hash" => "f" * 64 })
      get change_request_path(change)
      dump("change-swap")
      expect(text(".chg-effects #moves_swap")).to eq(moves)
      change.update_columns(state: "rejected")
      disk!(layout: "swap", unused: 20.gigabytes)
      tab
      dump("filesystem-room-swap")
      expect(line).to eq("More space to use since it grew. #{moves} Grow filesystem")
      grow_run!("failed")
      tab
      expect(line).to eq("Filesystem not grown. Details #{moves}. Retry")
      disk!(layout: "last", unused: 20.gigabytes)
      tab(dialog: "grow")
      expect([ page.at_css("#disk_swap"), line ]).to eq([ nil, "Filesystem not grown. Details Retry" ])
      post grow_disk_instance_path(db), params: { resize_request: { disk_gb: "60" } }
      expect(ChangeRequest.order(:id).last.moves_swap).to be(false)
    end

    it "isn't grown while a volume's change or a rebuild holds the instance" do
      disk!(unused: 20.gigabytes)
      change = grow!(200)
      tab
      expect(line).to eq("More space to use since it grew")
      expect { post grow_filesystem_instance_path(db) }.not_to change(Run, :count)
      expect(flash[:alert]).to eq("Change ##{change.id} (#{change.title}) is open on db-1: grow its filesystem once it is done.")
      change.update_columns(state: "rejected")
      allow(RebuildRequest).to receive(:busy_refusal).and_return("db-1 is being rebuilt.")
      expect { post grow_filesystem_instance_path(db) }.not_to change(Run, :count)
      expect(flash[:alert]).to eq("Its filesystem wasn't grown: db-1 is being rebuilt.")
    end

    # The instance was off at the apply, so nobody could say what is on its disk.
    it "never moves swap from a page that didn't say so: the first press stops there, and the next one is told" do
      grow_run!("failed")
      expect(db.reload.system_disk).to be_nil
      tab
      expect(line).to eq("Filesystem not grown. Details Retry")
      post grow_filesystem_instance_path(db)
      first = Run.order(:id).last
      expect(first.parameters).to include("keep_swap" => true)
      first.update!(state: "failed", failure_reason: "exit_status", started_at: Time.current, finished_at: Time.current)
      SystemDisk.record!(tenant: "shop", name: "db-1", reading: { "layout" => "swap", "unused" => 20.gigabytes, "why" => nil }) # as it leaves it
      tab
      expect(line).to eq("Filesystem not grown. Details #{SystemDisk::MOVES_SWAP}. Retry")
      post grow_filesystem_instance_path(db)
      expect(Run.order(:id).last.parameters).to eq("tenant" => "shop", "instance" => "db-1")
    end

    it "is tried again from a failed run's page" do
      run = grow_run!("failed")
      get run_path(run)
      expect(text("h1")).to eq("Couldn't grow db-1's filesystem")
      expect(page.at_css("#retry_system_disk").ancestors("form").first["action"]).to eq(grow_filesystem_instance_path(db))
      db.update!(system_disk: { "layout" => "swap", "unused" => 1, "why" => nil })
      get run_path(run)
      expect(page.at_css("#retry_system_disk").ancestors(".ask-row").first.text).to include(SystemDisk::MOVES_SWAP)
      run.update!(state: "succeeded", failure_reason: nil)
      get run_path(run)
      expect(page.at_css("#retry_system_disk")).to be_nil
    end
  end

  describe "the dialogs" do
    it "grows the system disk, saying nothing turns off, and that an instance that is off turns on" do
      tab(dialog: "grow")
      dump("dialog-grow-system")
      expect(dialog.at_css("h2").text).to eq("Grow db-1's system disk")
      expect(dialog.text.squish).to include("Now 40 GB New size", "Needs approval")
      expect(dialog.at_css("input[type=number]")["min"]).to eq("41")
      expect(dialog.at_css("#disk_power")).to be_nil
      expect(dialog["data-drawer-close-url-value"]).to eq(instance_path(db, tab: "disks"))
      expect(dialog["data-drawer-opener-value"]).to eq("grow_system_disk")
      db.update!(power_state: "off", guest_grows_disk: false)
      tab(dialog: "grow")
      expect(text("#disk_power")).to eq("db-1 is off. This turns it on, then off again.")
      expect(dialog.text).not_to include("by hand") # the console grows its filesystem, whatever made it (SYSTEM-DISK-GROW)

      post grow_disk_instance_path(db), params: { resize_request: { disk_gb: "60" } }
      change = ChangeRequest.order(:id).last
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(kind: "resize", title: "Grow db-1's system disk in shop to 60 GB", state: "proposing")
      expect(change.files).to eq([ { "write" => db_values.merge("disk_gb" => 60) } ])
      expect(flash[:notice]).to eq("Growing db-1's system disk. It needs your approval once it is ready.")
    end

    it "shows a refused grow again with the reason, and asks past 80% of the host" do
      grow = ->(gb, at: grow_disk_instance_path(web), **form) { post at, params: { resize_request: { disk_gb: gb }.merge(form) } }
      { "40" => "Disk must be more than 40 GB: a disk can grow, never shrink", "" => "Disk is required", "1.5" => "Disk must be a whole number" }.each do |gb, words|
        grow.(gb)
        expect(response).to have_http_status(:unprocessable_content), gb
        expect(text("#resize_request_disk_gb_error")).to start_with(words), gb
        expect(dialog.at_css("#resize_request_disk_gb")["aria-invalid"]).to eq("true")
      end
      grow.("600")
      expect(text("#disk_problems")).to include("Disk would need")
      grow.("330")
      expect(dialog.text).to include("Grow anyway, past 80% of the host")
      expect(text("#resize_request_accept_warning_error")).to eq("Disk would reach 480 of 500 GB (96%).")
      # A page from before the tab posts to Disks' address: taken the same.
      grow.("40", at: "/disks/#{web.id}/grow")
      expect(text("#resize_request_disk_gb_error")).to include("more than 40 GB")
      expect(page.at_css(".tabs [aria-current=page]").text).to eq("Disks")
      expect { grow.("330", at: "/disks/#{web.id}/grow", accept_warning: "1") }.to change(ChangeRequest, :count).by(1)
      grow.("450", accept_warning: "1") # a change is open now
      expect(text("#disk_problems")).to include("web-1 already has a change waiting")
    end

    it "grows a volume, saying that a running instance turns off and on again, and one that is off stays off" do
      tab(dialog: "grow", volume: db_data.id)
      dump("dialog-grow")
      expect(dialog.at_css("h2").text).to eq("Grow data")
      expect(text("#disk_power")).to eq("db-1 turns off and on again.")
      expect(dialog.at_css("input[type=number]")["min"]).to eq("101")
      db.update!(power_state: "off")
      tab(dialog: "grow", volume: db_data.id)
      dump("dialog-grow-off")
      expect(text("#disk_power")).to eq("The new space is there once db-1 is on.")
      db_data.update!(real_gb: nil, recorded_gb: 90) # vSphere's isn't known here: the worker reads it

      post grow_attached_volume_instance_path(db, volume_id: db_data.id), params: { volume_change_request: { size_gb: "100" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#volume_change_request_size_gb_error")).to eq("More than 100 GB: a disk can grow, never shrink")
      expect(response.headers["Cache-Control"]).to eq("no-store")
      post grow_attached_volume_instance_path(db, volume_id: db_data.id), params: { volume_change_request: { size_gb: "200" } }
      expect(ChangeRequest.order(:id).last).to have_attributes(kind: "volume_grow", volume_path: data["path"], grown_to: 200)
      expect(flash[:notice]).to start_with("Growing data.")
      # Never another instance's volume, whatever the address says.
      post grow_attached_volume_instance_path(web, volume_id: db_logs.id), params: { volume_change_request: { size_gb: "200" } }
      expect(response).to have_http_status(:not_found)
      tab(web, dialog: "grow", volume: db_logs.id)
      expect(dialog).to be_nil
    end

    it "adds a volume to this instance, whatever the form names, saying when its first turns it off or on" do
      tab(web, dialog: "add")
      dump("dialog-add-first")
      expect(dialog.at_css("h2").text).to eq("Add a volume to web-1")
      expect(dialog.at_css("select")).to be_nil
      expect(text("#mount_path")).to eq("Mounted at /srv/<name>")
      expect(text("#disk_power")).to eq("web-1 turns off and on again.")
      web.update!(power_state: "off")
      tab(web, dialog: "add")
      expect(text("#disk_power")).to eq("web-1 is off. This turns it on, then off again.")
      tab(dialog: "add")
      dump("dialog-add")
      expect(dialog.at_css("#disk_power")).to be_nil

      post add_volume_instance_path(db), params: { volume_request: { name: "data", size_gb: "" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#volume_request_name_error")).to eq("db-1 already has a volume named data")
      expect(text("#mount_path")).to eq("Mounted at /srv/data")
      post add_volume_instance_path(db), params: { volume_request: { name: "more", size_gb: "" } }
      expect(text("#volume_request_size_gb_error")).to include("whole number")
      post add_volume_instance_path(db), params: { volume_request: { name: "uploads", size_gb: "20", instance_id: web.id, action: "attach" } }
      expect(ChangeRequest.order(:id).last).to have_attributes(kind: "volume_add", instance_name: "db-1", title: "Add volume uploads (20 GB) to db-1 in shop")
      expect(flash[:notice]).to start_with("Adding uploads to db-1.")
      post add_volume_instance_path(db) # no form at all, and a change is open
      expect(text("#disk_problems")).to include("already has a change waiting")
    end

    # Reserved: both system disks, 80 GB, and db-1's volumes, 110 GB (QA-VOLUME-CAPACITY, FR-2.1).
    it "refuses a volume, or a volume's grow, past the host's disk total and asks past 80% of it" do
      add = ->(gb, **form) { post add_volume_instance_path(db), params: { volume_request: { name: "uploads", size_gb: gb }.merge(form) } }
      grow = ->(gb, **form) { post grow_attached_volume_instance_path(db, volume_id: db_data.id), params: { volume_change_request: { size_gb: gb }.merge(form) } }
      add.("311")
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#disk_problems")).to eq("Adds 311 GB disk. Disk would need 501 GB: 190 reserved + 311 requested, over the host's 500 GB by 1 GB.")
      expect(dialog.at_css("#volume_request_accept_warning")).to be_nil
      add.("310")
      dump("dialog-add-past-80")
      expect(dialog.text).to include("Add it anyway, past 80% of the host")
      expect(text("#volume_request_accept_warning_error")).to eq("Disk would reach 500 of 500 GB (100%).")
      expect(dialog.at_css("#volume_request_size_gb")["value"]).to eq("310")
      grow.("411")
      dump("dialog-grow-refused")
      expect(text("#disk_problems")).to eq("Adds 311 GB disk. Disk would need 501 GB: 190 reserved + 311 requested, over the host's 500 GB by 1 GB.")
      grow.("311")
      expect(dialog.text).to include("Grow anyway, past 80% of the host")
      expect(text("#volume_change_request_accept_warning_error")).to eq("Disk would reach 401 of 500 GB (80%).")
      expect(ChangeRequest.where(kind: %w[volume_add volume_grow])).to be_empty
      expect { grow.("311", accept_warning: "1") }.to change(ChangeRequest.where(kind: "volume_grow"), :count).by(1)
      ChangeRequest.where(kind: "volume_grow").delete_all
      expect { add.("310", accept_warning: "1") }.to change(ChangeRequest.where(kind: "volume_add"), :count).by(1)
    end

    it "attaches a volume whatever the host's disk total: it counts already" do
      cache = volume!("cache", "volumes/web-old/cache.vmdk", file: "web-old", gb: 400)
      expect { post attach_volume_instance_path(web), params: { volume_request: { volume_id: cache.id } } }.to change(ChangeRequest.where(kind: "volume_attach"), :count).by(1)
    end

    it "attaches one of the tenant's unattached volumes, chosen when there is more than one" do
      tab(web, dialog: "attach")
      expect(dialog).to be_nil # there is none
      cache = volume!("cache", "volumes/web-old/cache.vmdk", file: "web-old", gb: 20)
      tab(web, dialog: "attach")
      dump("dialog-attach")
      expect(dialog.css("option").map(&:text)).to eq([ "Choose a volume", "cache · 20 GB · from web-old, retired" ])
      expect(dialog.at_css("option[selected]")["value"]).to eq(cache.id.to_s)
      expect(text("#mount_path")).to eq("Mounted at /srv/cache")
      kept = volume!("data", "volumes/web-old/data.vmdk", file: "web-old")
      tab(web, dialog: "attach")
      expect(dialog.at_css("option[selected]")).to be_nil
      expect(text("#mount_path")).to eq("Mounted at /srv/<name>")
      tab(web, dialog: "attach", volume: kept.id)
      expect(dialog.at_css("option[selected]")["value"]).to eq(kept.id.to_s)

      attach = ->(id, to: web) { post attach_volume_instance_path(to), params: { volume_request: { volume_id: id } } }
      attach.("")
      expect(text("#volume_request_volume_id_error")).to eq("Choose a volume")
      attach.(db_data.id)
      expect(text("#volume_request_volume_id_error")).to eq("That volume isn't unattached any more")
      attach.(kept.id, to: db)
      expect(text("#disk_problems")).to eq("db-1 already has a volume named data")
      attach.(volume!("far", "volumes/app-1/far.vmdk", file: "app-1", tenant: "legacy/fleet").id)
      expect(text("#disk_problems")).to include("in another tenant")
      attach.(cache.id)
      expect(ChangeRequest.order(:id).last).to have_attributes(kind: "volume_attach", title: "Attach cache to web-1 in shop")
      expect(flash[:notice]).to start_with("Attaching cache to web-1.")
    end
  end
end

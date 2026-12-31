require "rails_helper"

# Volumes on the Disks screen (VOLUME-DISKS part 2, FR-7.1, ADR 0017; INSTANCE-DISKS-TAB; mockups
# instance-disks-overview.html, disks-dialogs.html#attach, disks-states.html): attached and unattached volume rows, All /
# Attached / Unattached, the waiting states, Attach, an Add posted by a page from before the tab, and the volumes step's Retry.
RSpec.describe "Disks: volumes", :signed_in, type: :request do
  let(:values) do
    { "name" => "web-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
      "image_ovf" => "/rails/storage/images/debian13-2026-w47.ova" }
  end
  let!(:web) { Instance.create!(tenant: "legacy/fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, disk_count: 1) }
  let!(:db) { Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 60, disk_count: 2) }
  let!(:other) { Instance.create!(tenant: "legacy/homealert", name: "app-1", address: "module.app-1", in_git: true, in_state: true, num_cpus: 1, memory_mb: 2048, disk_gb: 20, disk_count: 1) }
  let(:data) { { "name" => "data", "size_gb" => 100, "unit" => 1, "path" => "volumes/db-1/data.vmdk" } }
  let(:db_values) { values.merge("name" => "db-1", "disk_gb" => 60, "disk_uuid" => true, "volumes" => [ data ]) }

  def merged!(instance, write, kind: "request")
    ChangeRequest.create!(root: instance.tenant, title: "#{kind} #{instance.name}", state: "applied", kind:, files: [ { "write" => write } ], merge_sha: "c" * 40, merged_at: 1.day.ago,
                          **ChangeRequest.requested_by(operator))
  end

  def volume!(name, path:, instance: nil, file: nil, tenant: "legacy/fleet", **sizes)
    Volume.create!(tenant:, address: "vsphere_virtual_disk.#{path.split('/')[1]}_#{name}", path:, name:, instance_name: instance, attached_to: instance, volumes_file: file,
                   observed_at: Time.current, **{ declared_gb: 50, recorded_gb: 50 }.merge(sizes))
  end

  let!(:db_data) { volume!("data", path: "volumes/db-1/data.vmdk", instance: "db-1", declared_gb: 100, recorded_gb: 100, real_gb: 100, unit_number: 1) }
  let!(:kept) { volume!("data", path: "volumes/web-old/data.vmdk", file: "web-old") }

  before do
    freeze_time
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 1000, set_by_label: "owner@example.com")
    merged!(web, values)
    merged!(db, db_values)
    merged!(other, values.merge("name" => "app-1"))
  end

  def page = Nokogiri::HTML(response.body)

  def rows = page.css(".tl .tn")

  # Its disk, its instance and its use.
  def cells(row) = %w[.c-disk .c-inst .c-use].map { row.at_css(_1).text.squish }

  def counts = page.css(".segs a, .need").map { _1.text.squish }

  def add(**form) = post disk_volume_path, params: { volume_request: { action: "add" }.merge(form) }

  it "says in the dialog what only the change's own checks refuse" do
    change = ChangeRequest.new.tap { _1.errors.add(:files, "aren't generated files") }
    allow(ChangeRequest).to receive(:propose!).and_raise(ActiveRecord::RecordInvalid.new(change))
    attach(instance_id: web.id)
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("dialog .notice-alert").text).to eq("Nothing was changed: Validation failed: Files aren't generated files.")
  end

  def attach(**form) = post disk_volume_path, params: { volume_request: { action: "attach", volume_id: kept.id }.merge(form) }

  it "lists attached volumes under their instance and unattached ones last, with use at /srv/<name>, and counts each view" do
    SizeSample.create!(tenant: "legacy/fleet", name: "db-1", kind: "filesystem", subject: "/srv/data", bytes: 71, capacity: 100, taken_at: Time.current)
    volume!("gone", path: "volumes/nobody/gone.vmdk", instance: "nobody") # its instance isn't current, and no volumes file holds it
    get disks_path
    expect(rows.map { cells(_1).first(2) }).to eq([ [ "System disk System, 20 GB, at /", "app-1 homealert (Legacy) Legacy" ], [ "System disk System, 60 GB, at /", "db-1 fleet (Legacy) Legacy" ],
                                                     [ "data Volume, 100 GB, at /srv/data", "db-1 fleet (Legacy) Legacy" ], [ "System disk System, 40 GB, at /", "web-1 fleet (Legacy) Legacy" ],
                                                     [ "data Volume, 50 GB", "Not attached From web-old, retired" ] ])
    attached = page.at_css("#volume_#{db_data.id}")
    expect(cells(attached)[2]).to eq("71 of 100 Bytes")
    expect(attached.css(".c-act a")).to be_empty # it needs nothing
    expect(attached.css(".mr a").map { [ _1.text, _1["href"] ] }).to eq([ [ "Grow", instance_path(db, tab: "disks", dialog: "grow", volume: db_data.id) ], [ "Detach", instance_path(db, tab: "disks", dialog: "detach", volume: db_data.id) ],
                                                                         [ "Open db-1", instance_path(db) ] ])
    expect(attached.at_css(".hit")["href"]).to eq(instance_path(db, tab: "disks"))
    unattached = page.at_css("#volume_#{kept.id}")
    expect(cells(unattached)[2..]).to eq([ "Not in use" ])
    expect(unattached.at_css(".hit")).to be_nil
    expect(unattached.at_css("a#attach_#{kept.id}")["href"]).to eq(disks_path(attach: kept.id))
    expect(counts).to eq([ "All5", "System3", "Volumes2", "Nearly full0", "Not attached1" ])
    expect([ unattached.css(".c-act a").map(&:text), unattached.css(".mr a").map(&:text) ]).to eq([ %w[Attach], %w[Grow Delete] ])

    get disks_path(show: "unattached")
    expect(rows.map { _1["id"] }).to eq([ "volume_#{kept.id}" ])
    expect(page.at_css("#show_unattached")["aria-current"]).to eq("true")
    expect(page.at_css("#disk_filters input[name=show]")["value"]).to eq("unattached")
    get disks_path(show: "attached", instance: "db-1")
    expect(rows.size).to eq(2)
    expect(counts).to eq([ "All2", "System1", "Volumes1", "Nearly full0", "Not attached0" ]) # an unattached volume is no instance's
    get disks_path(kind: "volume")
    expect(rows.map { _1["id"] }).to eq([ "volume_#{db_data.id}", "volume_#{kept.id}" ])
    get disks_path(kind: "system", show: "unattached")
    expect([ rows.size, counts.last ]).to eq([ 0, "Not attached0" ])
    get disks_path(q: "web-old")
    expect(rows.map { _1["id"] }).to eq([ "volume_#{kept.id}" ])
    get disks_path(q: "/srv/data")
    expect(rows.map { _1["id"] }).to eq([ "volume_#{db_data.id}" ])
    get disks_path(format: :csv, show: "unattached")
    expect(response.body.lines.size).to eq(1) # no instance listed: no samples
  end

  it "shows vSphere's size, and the one Terraform's state records when they differ (VOLUMES-SPIKE quirk 1)" do
    db_data.update!(recorded_gb: 120)
    get disks_path
    expect(page.at_css("#volume_#{db_data.id} .c-disk").text.squish).to eq("data Volume, 100 GB, at /srv/data State says 120 GB")
    db_data.update!(recorded_gb: 100)
    get disks_path
    expect(page.at_css("#volume_#{db_data.id}_stale")).to be_nil
  end

  # The provider never reads an attached volume's size, so a plan has none or 0 for it.
  it "shows an attached volume's declared size, with no mismatch, when vSphere's is missing or zero" do
    [ nil, 0 ].each do |real|
      [ 100, 120 ].each do |recorded|
        db_data.update!(real_gb: real, recorded_gb: recorded)
        get disks_path
        expect(page.at_css("#volume_#{db_data.id} .c-disk").text.squish).to eq("data Volume, 100 GB, at /srv/data"), [ real, recorded ].inspect
      end
    end
    kept.update!(real_gb: nil, recorded_gb: 40)
    get disks_path
    expect(page.at_css("#volume_#{kept.id} .c-size").text.squish).to eq("40 GB") # unattached: what state records
    kept.update!(real_gb: 50)
    get disks_path
    expect(page.at_css("#volume_#{kept.id} .c-disk").text.squish).to eq("data Volume, 50 GB State says 40 GB")
  end

  it "says Adding or Attaching while a volume's change is open, linked to it, in place of the volume it takes" do
    adding = ChangeRequest.propose!(root: "legacy/fleet", title: "Add logs", kind: "volume_add", actor: operator,
                                    files: [ { "write" => db_values.merge("volumes" => [ data, { "name" => "logs", "size_gb" => 10, "unit" => 2, "path" => "volumes/db-1/logs.vmdk" } ]) } ])
    attaching = ChangeRequest.propose!(root: "legacy/fleet", title: "Attach data", kind: "volume_attach", actor: operator,
                                       files: [ { "write" => values.merge("disk_uuid" => true, "volumes" => [ { "name" => "data", "size_gb" => 50, "unit" => 1, "path" => kept.path } ]) },
                                                { "volumes" => { "name" => "web-old", "volumes" => [] } } ])
    attaching.update!(pr_number: 55)
    ChangeRequest.propose!(root: "legacy/homealert", title: "Add on a gone one", kind: "volume_add", actor: operator,
                           files: [ { "write" => values.merge("name" => "app-1", "disk_uuid" => true, "volumes" => [ data.merge("path" => "volumes/app-1/data.vmdk") ]) } ])
    other.update!(removed_at: Time.current)
    get disks_path
    logs = page.at_css("#change_#{adding.id}_logs")
    expect(cells(logs)).to eq([ "logs Adding Volume, 10 GB, at /srv/logs", "db-1 fleet (Legacy) Legacy", "Not there yet" ])
    expect(logs.css(".c-act a, .mr a").map { [ _1.text, _1["href"] ] }).to eq([ [ "See change", change_request_path(adding) ] ])
    expect(logs.at_css(".c-act a")["aria-label"]).to eq("See change to #{logs.at_css("strong").text.split.first}") # its name starts with its words
    expect(logs.at_css(".hit")["href"]).to eq(instance_path(db, tab: "disks"))
    taking = page.at_css("#change_#{attaching.id}_data")
    expect(cells(taking)).to eq([ "data Attaching Volume, 50 GB, at /srv/data", "web-1 fleet (Legacy) Legacy", "Not there yet" ])
    expect(page.at_css("#volume_#{kept.id}")).to be_nil
    expect(counts).to eq([ "All5", "System2", "Volumes3", "Nearly full0", "Not attached0" ])
  end

  # An Add from a page open since before the tab (instance_disks_spec.rb has the tab's).
  describe "Add volume, posted to its old address" do
    it "writes the instance's file with the volume at the next free unit, and disk.EnableUUID on" do
      add(instance_id: db.id, name: "logs", size_gb: "10")
      change = ChangeRequest.order(:id).last
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(kind: "volume_add", title: "Add volume logs (10 GB) to db-1 in fleet (Legacy)", state: "proposing", target_path: "tf-config/projects/fleet/instance_db-1.tf")
      expect(change.files).to eq([ { "write" => db_values.merge("volumes" => [ data, { "name" => "logs", "size_gb" => 10, "unit" => 2, "path" => "volumes/db-1/logs.vmdk", "create_directories" => false } ]) } ])
      expect(change.file_operations.sole.last.body).to include("volume_units = {\n    data = 1\n    logs = 2\n  }", %(resource "vsphere_virtual_disk" "db-1_logs" {))
      expect(flash[:notice]).to start_with("Adding logs to db-1.")
      add(instance_id: web.id, name: "uploads", size_gb: "5")
      expect(ChangeRequest.order(:id).last.files.sole["write"]).to include("disk_uuid" => true, "volumes" => [ { "name" => "uploads", "size_gb" => 5, "unit" => 1, "path" => "volumes/web-1/uploads.vmdk", "create_directories" => false } ])
    end

    it "goes on at the tab when refused, with what was typed and why: a name taken, a bad name or size, or an instance it can't change" do
      volume!("cache", path: "volumes/web-1/cache.vmdk", file: "web-1") # a web-1 retired before kept it
      volume!("shared", path: "volumes/web-1/shared.vmdk", instance: "web-1", tenant: "legacy/homealert")
      {
        { instance_id: db.id, name: "data", size_gb: "10" } => [ :name, "db-1 already has a volume named data" ],
        { instance_id: web.id, name: "cache", size_gb: "10" } => [ :name, "volumes/web-1/cache.vmdk is already a volume: choose another name" ],
        { instance_id: web.id, name: "shared", size_gb: "10" } => [ :name, "volumes/web-1/shared.vmdk is already a volume: choose another name" ], # another tenant's: one datastore
        { instance_id: web.id, name: "Data", size_gb: "10" } => [ :name, "Use 1 to 12 lowercase letters, digits and hyphens, starting with a letter" ],
        { instance_id: web.id, name: "postgres-data", size_gb: "10" } => [ :name, "Use 1 to 12 lowercase letters, digits and hyphens, starting with a letter" ],
        { instance_id: web.id, name: "logs", size_gb: "0" } => [ :size_gb, "Use a whole number of GB from 1 to 65,536" ],
        { instance_id: web.id, name: "logs", size_gb: "" } => [ :size_gb, "Use a whole number of GB from 1 to 65,536" ],
        { instance_id: "", name: "logs", size_gb: "1" } => [ :instance_id, "Choose an instance" ]
      }.each do |form, (field, words)|
        add(**form)
        expect(flash[:alert]).to start_with("Nothing was done. #{words}."), form.inspect
        next expect(response).to redirect_to(disks_path) if field == :instance_id

        on = form[:instance_id] == db.id ? db : web
        expect(response).to redirect_to(instance_path(on, tab: "disks", dialog: "add", name: form[:name], size_gb: form[:size_gb].presence)), form.inspect
      end
      add(instance_id: db.id, name: "data", size_gb: "10")
      follow_redirect!
      expect(page.at_css("dialog#disk_dialog input#volume_request_name")["value"]).to eq("data")
      expect(page.at_css("dialog#disk_dialog input#volume_request_size_gb")["value"]).to eq("10")
      ChangeRequest.propose!(root: "legacy/fleet", title: "Resize", kind: "resize", actor: operator, files: [ { "write" => values.merge("num_cpus" => 4) } ])
      add(instance_id: web.id, name: "logs", size_gb: "10")
      expect(flash[:alert]).to include("already has a change waiting")
      expect(ChangeRequest.where(kind: "volume_add")).to be_empty
    end

    it "refuses an instance whose VM has disks its file doesn't declare, or not read yet, and the console's own instance's first volume" do
      web.update!(disk_count: nil)
      expect(VolumeRequest.new(action: "add", instance_id: web.id, name: "logs", size_gb: 1).tap(&:valid?).errors[:instance_id])
        .to eq([ "web-1's disks haven't been read yet: refresh, then add a volume" ])
      expect(VolumeRequest.new(action: "attach", volume_id: kept.id, instance_id: web.id).tap(&:valid?).errors[:instance_id])
        .to eq([ "web-1's disks haven't been read yet: refresh, then attach a volume" ])
      web.update!(disk_count: 2)
      form = VolumeRequest.new(action: "add", instance_id: web.id, name: "logs", size_gb: 1)
      expect(form).not_to be_valid
      expect(form.errors[:instance_id]).to eq([ "web-1 has disks its file doesn't declare: add volumes once its file declares them" ])
      web.update!(disk_count: 1)
      allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(console_vm: { tenant: "legacy/fleet", name: "web-1" }))
      form = VolumeRequest.new(action: "add", instance_id: web.id, name: "logs", size_gb: 1)
      expect(form).not_to be_valid
      expect(form.errors[:instance_id]).to eq([ "web-1 runs the console: its first volume would power it off mid-apply" ])
      allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(console_vm: { tenant: "legacy/fleet", name: "db-1" }))
      expect(VolumeRequest.new(action: "add", instance_id: db.id, name: "logs", size_gb: 1)).to be_valid # disk.EnableUUID is on already: no power-off
    end

    it "refuses an instance with every unit taken" do
      full = Generated::InstanceFile::VOLUME_UNITS.map { |unit| { "name" => "v#{unit}", "size_gb" => 1, "unit" => unit, "path" => "volumes/db-1/v#{unit}.vmdk" } }
      merged!(db, db_values.merge("volumes" => full), kind: "volume_add")
      form = VolumeRequest.new(action: "add", instance_id: db.id, name: "more", size_gb: 1)
      expect(form).not_to be_valid
      expect(form.errors[:instance_id]).to eq([ "db-1 has no free SCSI unit for another volume" ])
    end

    it "turns the database's refusal of a second pending change into the form's error" do
      form = VolumeRequest.new(action: "add", instance_id: web.id, name: "logs", size_gb: 1)
      allow(ChangeRequest).to receive(:propose!).and_raise(ActiveRecord::RecordNotUnique)
      expect(form.submit!(actor: operator)).to be_nil
      expect(form.errors[:base]).to eq([ "Another change for web-1 was opened just now: open it from Activity, or try again." ])
      expect(VolumeRequest.new(action: "add").conflict_message).to include("this instance")
    end
  end

  describe "Attach" do
    it "opens over the list, offering only the instances in the volume's own tenant (owner, 2026-12-20)" do
      get disks_path(attach: kept.id, show: "unattached")
      dialog = page.at_css("dialog#volume_dialog")
      expect(dialog.at_css("h2").text).to eq("Attach data")
      expect(dialog.text).to include("data, 50 GB, from web-old, retired.", "/srv/data")
      expect(dialog.css("select#volume_request_instance_id option").map(&:text)).to eq([ "Choose an instance", "db-1", "web-1" ])
      expect(dialog["data-drawer-opener-value"]).to eq("attach_#{kept.id}")
      expect(dialog.at_css("#volume_powers_off").text).to eq("An instance's first volume turns it off and on again, and one that is off is turned on.")
      get disks_path(attach: db_data.id)
      expect(page.at_css("main dialog")).to be_nil # attached already
    end

    it "writes the instance's file with the volume, and its volumes file without it, deleted with its last" do
      second = volume!("logs", path: "volumes/web-old/logs.vmdk", file: "web-old", declared_gb: 3)
      attach(instance_id: web.id)
      change = ChangeRequest.order(:id).last
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(kind: "volume_attach", title: "Attach data to web-1 in fleet (Legacy)", target_path: "tf-config/projects/fleet/instance_web-1.tf")
      expect(change.files).to eq([ { "write" => values.merge("disk_uuid" => true, "volumes" => [ { "name" => "data", "size_gb" => 50, "unit" => 1, "path" => "volumes/web-old/data.vmdk" } ]) },
                                   { "volumes" => { "name" => "web-old", "volumes" => [ { "name" => "logs", "size_gb" => 3, "path" => second.path } ] } } ])
      expect(change.file_operations.last.last.path).to eq("tf-config/projects/fleet/volumes_web-old.tf")
      expect(flash[:notice]).to start_with("Attaching data to web-1.")
      change.update!(state: "rejected")
      second.update!(removed_at: Time.current)
      attach(instance_id: web.id)
      expect(ChangeRequest.order(:id).last.file_operations.last).to eq([ :delete, "tf-config/projects/fleet/volumes_web-old.tf" ])
    end

    it "refuses an instance in another tenant, a name the instance has, a volume no longer unattached, and one whose file is changing" do
      attach(instance_id: other.id)
      expect(page.at_css("#volume_request_instance_id_error").text).to eq("app-1 is in another tenant: a volume is attached only within its own")
      attach(instance_id: db.id)
      expect(page.at_css("#volume_request_name_error").text).to eq("db-1 already has a volume named data")
      attach(instance_id: web.id, volume_id: db_data.id)
      expect(page.at_css("#volume_request_volume_id_error").text).to eq("That volume isn't unattached any more")
      kept.update!(declared_gb: nil)
      attach(instance_id: web.id)
      expect(page.at_css("#volume_request_volume_id_error").text).to eq("Its size isn't known yet: refresh, then attach it")
      kept.update!(declared_gb: 50, volumes_file: nil, instance_name: nil)
      expect(VolumeRequest.new(action: "attach", volume_id: kept.id, instance_id: web.id).tap(&:valid?).errors[:volume_id]).to eq([ "Its volumes file isn't on main yet: refresh, then attach it" ])
      kept.update!(volumes_file: "web-old")
      open = ChangeRequest.propose!(root: "legacy/fleet", title: "Attach it elsewhere", kind: "volume_attach", actor: operator,
                                    files: [ { "write" => db_values.merge("volumes" => [ data, { "name" => "other", "size_gb" => 1, "unit" => 2, "path" => "volumes/web-old/other.vmdk" } ]) },
                                             { "volumes" => { "name" => "web-old", "volumes" => [] } } ])
      attach(instance_id: web.id)
      expect(page.at_css("#volume_request_volume_id_error").text).to eq("Change ##{open.id} changes its volumes file: finish it first")
      expect(ChangeRequest.where(kind: "volume_attach").count).to eq(1)
    end
  end

  # A Grow that left db-1 off left the filesystem as it was (owner, 2026-12-21).
  it "says when a Grow left a volume's filesystem as it was, its instance off, and offers Grow filesystem while the instance runs" do
    db.update!(power_state: "on")
    grow = ->(at) do
      ChangeRequest.create!(root: "legacy/fleet", title: "Grow volume data on db-1", state: "applied", kind: "volume_grow", volume_path: db_data.path,
                            files: [ { "write" => db_values.merge("volumes" => [ data.merge("size_gb" => 200) ]) } ], merge_sha: "c" * 40, merged_at: at,
                            filesystem_ungrown_at: at, **ChangeRequest.requested_by(operator))
    end
    grow.(2.hours.ago)
    latest = grow.(1.hour.ago)
    latest.update_columns(root: "web") # its tenant moved or renamed since: matched by the volume's path (review of #358)
    # A volume retired since: an Attach's own volumes step grows it, so nothing waits.
    retired = ChangeRequest.new(root: "legacy/fleet", title: "Grow volume data on web-old", state: "applied", kind: "volume_grow", volume_path: kept.path,
                                target_path: "tf-config/projects/fleet/instance_web-old.tf", files: [], filesystem_ungrown_at: 1.hour.ago, **ChangeRequest.requested_by(operator))
    retired.save!(validate: false)
    get disks_path
    ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "disks-ungrown.html"), response.body)
    expect(page.at_css("#volume_#{db_data.id}_ungrown").text).to eq("Filesystem not grown: db-1 was off")
    expect(page.at_css("#volume_#{kept.id}_ungrown")).to be_nil
    get instance_path(db, tab: "disks")
    expect(page.at_css("#volume_#{db_data.id}_ungrown").text.squish).to eq("More space to use since it grew Grow filesystem")
    button = page.at_css("#grow_filesystem_#{db_data.id}")
    expect(button["aria-label"]).to eq("Grow data's filesystem")
    expect(button.ancestors("form").first["action"]).to eq(mount_volumes_path(db))
    post mount_volumes_path(db)
    expect(Run.order(:id).last).to have_attributes(job_type: "volumes", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1" })

    db.update!(power_state: "off") # it grows when db-1 is on
    get disks_path
    ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "disks-ungrown-off.html"), response.body)
    expect(page.at_css("#volume_#{db_data.id}_ungrown").text).to eq("Filesystem not grown: db-1 was off")
    get instance_path(db, tab: "disks")
    expect(page.at_css("#volume_#{db_data.id}_ungrown").text.squish).to eq("More space to use once db-1 is on")
    expect(page.at_css("#grow_filesystem_#{db_data.id}")).to be_nil

    ChangeRequest.where(volume_path: db_data.path).update_all(filesystem_ungrown_at: nil) # its success clears the mark (Runs::VolumesJob)
    [ disks_path, instance_path(db, tab: "disks") ].each do |at|
      get at
      expect(page.at_css("#volume_#{db_data.id}_ungrown, #grow_filesystem_#{db_data.id}")).to be_nil
    end
  end

  # Review of #358: a second Grow, or any volume change, open on the instance holds the volumes step back.
  it "refuses Grow filesystem while a volume change is open on the instance, and shows the change in its place" do
    db.update!(power_state: "on")
    ChangeRequest.create!(root: "legacy/fleet", title: "Grow volume data on db-1", state: "applied", kind: "volume_grow", volume_path: db_data.path,
                          files: [ { "write" => db_values.merge("volumes" => [ data.merge("size_gb" => 200) ]) } ], merge_sha: "c" * 40, merged_at: 1.hour.ago,
                          filesystem_ungrown_at: 1.hour.ago, **ChangeRequest.requested_by(operator))
    second = ChangeRequest.create!(root: "legacy/fleet", title: "Grow volume data on db-1 again", state: "waiting_for_approval", kind: "volume_grow", volume_path: db_data.path,
                                   files: [ { "write" => db_values.merge("volumes" => [ data.merge("size_gb" => 300) ]) } ], **ChangeRequest.requested_by(operator))
    get instance_path(db, tab: "disks")
    expect(page.at_css("#volume_#{db_data.id}_ungrown, #grow_filesystem_#{db_data.id}")).to be_nil
    expect(page.at_css("#volume_#{db_data.id}_state a")["href"]).to eq(change_request_path(second))
    expect { post mount_volumes_path(db) }.not_to(change { Run.where(job_type: "volumes").count })
    expect(response).to redirect_to(instance_path(db, tab: "disks"))
    expect(flash[:alert]).to eq("Change ##{second.id} (Grow volume data on db-1 again) is open on db-1: run the volumes step once it is done.")
  end

  it "runs the volumes step again from a failed run's page, once at a time" do
    run = Run.create!(job_type: "volumes", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1" }, root: "legacy/fleet", state: "failed", failure_reason: "exit_status", **Run.starter_columns(operator))
    get run_path(run)
    expect(page.at_css("#retry_volumes")).to be_present
    expect(page.at_css("#run_result").text.squish).to eq("Result Try again It never formats a disk that has data.")
    post mount_volumes_path(db)
    started = Run.order(:id).last
    expect(started).to have_attributes(job_type: "volumes", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1" })
    expect(response).to redirect_to(run_path(started))
    post mount_volumes_path(db)
    expect(response).to redirect_to(instance_path(db, tab: "disks"))
    expect(flash[:alert]).to eq("The volumes step on db-1 is already running.")
    get run_path(started)
    expect(page.at_css("#retry_volumes")).to be_nil
    db.update!(removed_at: Time.current)
    get run_path(run)
    expect(page.at_css("#retry_volumes")).to be_nil
  end
end

require "rails_helper"

# Moving PostgreSQL's data to another disk of its instance, on screen (MOUNT-MOVE, FR-7.3; mockups mount-move*.html): what
# each disk holds, the dialog and its refusals, the change's page, the old copy, and what waits meanwhile, by the button and
# by its address. What the worker does is data_move_spec.rb's.
#
# MOVE_DUMPS=<folder> saves each page as it renders, for the pull request's pictures.
RSpec.describe "Moving PostgreSQL's data", :signed_in, type: :request do
  let(:orders) { { "name" => "orders", "size_gb" => 100, "unit" => 1, "path" => "volumes/db-1/orders.vmdk" } }
  let(:logs) { { "name" => "logs", "size_gb" => 20, "unit" => 2, "path" => "volumes/db-1/logs.vmdk" } }
  let(:values) do
    { "name" => "db-1", "num_cpus" => 4, "memory_mb" => 8192, "disk_gb" => 80, "guest_id" => "debian12_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "network" => "tenant",
      "disk_uuid" => true, "image_ovf" => "/rails/storage/images/debian13-2026-w47.ova", "volumes" => [ orders, logs ] }
  end
  let!(:shop) { new_tenant!("shop", posture: "public", root_written: true, interface_identifier: "opt8") }
  let!(:db) do
    ChangeRequest.create!(root: "shop", title: "Request db-1", state: "applied", files: [ { "write" => values } ], merge_sha: "c" * 40, merged_at: 3.days.ago, created_at: 3.days.ago, guest_grows_disk: true,
                          **ChangeRequest.requested_by(operator))
    Instance.create!(tenant: "shop", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 4, memory_mb: 8192, disk_gb: 80, power_state: "on", guest_id: "debian12_64Guest",
                     os: "Debian 13", dns_name: "db-1.example.net", ipv4: "10.28.192.4", network: "tenant", disk_count: 3, guest_grows_disk: true, observed_at: Time.current)
  end
  let(:backups) { { "backup_agent" => { "method" => "pgbackrest", "databases" => %w[shop], "at" => "02:00" } } }
  let(:gb) { 1.gigabyte }
  let(:postgres) { { "app_user" => "shop", "app_databases" => %w[shop], "app_password" => { "secret" => "SHOP_DB_PASSWORD" } } }
  let(:now) { Time.current.change(usec: 0) }

  before do
    get root_path # its words after signing in
    ServiceSecret.put!(name: "SHOP_DB_PASSWORD", value: "a-password-for-the-shop", actor: operator)
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    [ orders, logs ].each do |volume|
      Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.db-1_#{volume['name']}", path: volume["path"], name: volume["name"], instance_name: "db-1", attached_to: "db-1", observed_at: Time.current,
                     declared_gb: volume["size_gb"], recorded_gb: volume["size_gb"], real_gb: volume["size_gb"])
    end
    sample!("/", 52, 80)
    sample!("/srv/orders", 12, 100)
    sample!("/srv/logs", 9, 20)
    PostgresRead.create!(tenant: "shop", name: "db-1", read_at: Time.current,
                         data: { "server" => { "version" => "17.6", "started_at" => 9.days.ago.to_i, "connections" => 14, "max_connections" => 100, "data_checksums" => "on" }, "latest_version" => "17.7",
                                 "databases" => [ { "name" => "shop", "bytes" => 41 * gb } ],
                                 "sessions" => [], "tables" => {}, "dead" => [], "bloat" => [], "unused" => [], "largest" => [] })
    serving(backups)
    Integration.transaction do
      Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXk' * 9}\n-----END OPENSSH PRIVATE KEY-----", actor: operator)
    end
  end

  def esxi! = allow_any_instance_of(RebootBoard).to(receive(:vsphere?).and_return(true)) # rubocop:disable RSpec/AnyInstance

  # No card or dialog names a mechanism (screen principles; owner, 2026-12-21).
  after do
    shown = response&.media_type == "text/html" ? page.css(".disk-cards, dialog#disk_dialog, #data_moving").map(&:text).join(" ") : ""
    expect(shown).not_to match(/pull request|\bplan\b|\bapply\b|\bapplied\b|\bmerged?\b|\bADR\b|\.tf\b|worker/i)
  end

  def serving(more = {}, volume: nil)
    row = InstanceService.find_or_initialize_by(tenant: "shop", name: "db-1")
    row.update!(state: "generated", services: { "docker" => {}, "postgres" => { **postgres, "data_volume" => volume }.compact, **more }, commit_sha: "a" * 40, synced_at: Time.current)
  end

  def sample!(subject, used, of) = SizeSample.where(subject:).delete_all && SizeSample.create!(tenant: "shop", name: "db-1", kind: "filesystem", subject:, bytes: used * gb, capacity: of * gb, taken_at: now)

  def move!(state: "applying", to: "orders", from: nil, again: false, **attributes)
    services = { "docker" => {}, "postgres" => { **postgres, "data_volume" => to }.compact }
    move = { "service" => "postgres", "input" => "data_volume", "from" => from, "to" => to, "backup" => 7, "found" => { "bytes" => 41 * gb, "stops" => %w[web] } }.merge(attributes.delete(:move) || {})
    facts = { "rows" => [ { "label" => "PostgreSQL's data, 41 GB", "was" => "System disk", "value" => "orders" } ], "effects" => [], "also" => [], "complete" => true }
    change = ChangeRequest.create!(root: "shop", title: "Move PostgreSQL data directory on db-1 in shop to volume #{to}", kind: "services", state:, files: [ { "services" => { "name" => "db-1", "services" => services, "move" => move } } ],
                                   pr_number: 42, approved_plan_hash: ("f" * 64 if state != "proposing"), approved_head_sha: ("d" * 40 if state != "proposing"), approved_by_label: "jane@example.com", approved_at: 20.minutes.ago, plan_hash: "f" * 64, plan_summary: facts.merge("plan_hash" => "f" * 64), **attributes, **ChangeRequest.requested_by(operator))
    run = Run.create!(job_type: "service_apply", root: "shop", parameters: { "tenant" => "shop", "change_request" => change.id }, state: { "applying" => "running", "applied" => "succeeded" }.fetch(state, "failed"),
                      started_at: 20.minutes.ago, finished_at: (Time.current if state != "applying"), **({ failure_reason: "refused" } if state == "failed").to_h, **Run.starter_columns(operator))
    change.update_columns(apply_run_id: run.id)
    change.update_columns(**ChangeRequest::APPROVAL_CLEARED, replan_head_sha: "d" * 40) if again
    change
  end

  # [name, state, seconds it took], one after another, the last of them now.
  def steps!(change, *steps)
    at = Time.current - steps.sum(&:last).seconds
    steps.each do |name, state, took|
      ChangeStep.create!(change_request: change, apply_run: change.apply_run, run: change.apply_run, name:, state:, started_at: at, finished_at: (at + took if state != "running"), first_line: 1)
      at += took
    end
    change
  end

  def copied!(change, bytes)
    change.apply_run.log_lines.create!(position: 1, stream: "out", text: %(    "msg": #{"OP_WORKS_POSTGRES_MOVING #{{ doing: 'copying', copied: bytes, of: 41 * gb }.to_json}".to_json}))
    change
  end

  def copying = copied!(steps!(move!, [ "final_checks", "done", 8 ], [ "copy_data", "running", 372 ]), 18 * gb)

  def stopped = steps!(move!, [ "final_checks", "done", 8 ], [ "copy_data", "done", 843 ], [ "stop_service", "done", 4 ], [ "copy_changes", "running", 12 ])

  def moved!(**kept)
    change = steps!(move!(state: "applied", merge_sha: "e" * 40, merged_at: 5.minutes.ago,
                          move: { "moved" => { "at" => "2026-12-24T14:16:00Z", "seconds" => 34 }, "kept" => { "path" => "/opt/postgres/data.moved-1", "bytes" => 41 * gb, **kept } }),
                    [ "final_checks", "done", 8 ], [ "copy_data", "done", 843 ], [ "stop_service", "done", 4 ], [ "copy_changes", "done", 21 ], [ "start_moved", "done", 9 ])
    serving(backups, volume: "orders")
    change
  end

  def page = Nokogiri::HTML(response.body)

  def dialog = page.at_css("dialog#disk_dialog")

  def text(css) = page.at_css(css)&.text&.squish

  def tab(name = "disks", **params) = get(instance_path(db, tab: name, **params))

  def holds(disk) = page.css("##{disk} .holds").map { _1.text.squish }

  def volume(name) = Volume.find_by!(name:)

  def follow = follow_redirect!

  def steps_shown = page.css(".chg-run li").map { [ _1.at_css(".nm").children.find(&:text?).text.squish, _1["class"] ] }

  def dump(name)
    return unless ENV["MOVE_DUMPS"]

    FileUtils.mkdir_p(ENV["MOVE_DUMPS"])
    File.write(File.join(ENV["MOVE_DUMPS"], "#{name}.html"), response.body)
  end

  describe "where it is" do
    before { esxi! }

    it "lists what each disk holds, PostgreSQL's data with its size and Move, Docker's without" do
      tab
      dump("mount-move")
      expect(holds("system_disk")).to eq([ "PostgreSQL's data 41 GB Move", "Docker's data" ])
      expect(holds("volume_#{volume('orders').id}")).to be_empty
      get disks_path
      dump("mount-move-list")
      row = page.at_css("#system_#{db.id}")
      expect(row.at_css(".c-data").text.squish).to eq("Docker, PostgreSQL")
      expect(row.css("li").map { _1.text.squish }).to eq([ "Grow", "Move PostgreSQL's data", "Open db-1" ])
      expect(page.css("li a").map(&:text).count("Move PostgreSQL's data")).to eq(1)
    end

    it "lists an input from before placement by its name, without Move" do
      serving({ "backup_agent" => { "scratch" => "/srv/logs/tmp" } })
      tab
      expect(holds("volume_#{volume('logs').id}")).to eq([ "backup_agent's scratch" ])
    end
  end

  describe "the dialog" do
    before { esxi! }

    it "says where it can go and the room there, then backs up first, which holds nothing" do
      tab(dialog: "move")
      dump("mount-move-dialog")
      expect(dialog.at_css("h2").text).to eq("Move PostgreSQL's data")
      expect(dialog.css(".mm-to").map { _1.text.squish }).to eq([ "orders Volume, 100 GB 88 GB free", "logs Volume, 20 GB 11 GB free, too small" ])
      expect(dialog.css("input[type=radio]").map { [ _1["value"], _1["checked"].present?, _1["disabled"].present? ] }).to eq([ [ "orders", true, false ], [ "logs", false, true ] ])
      expect(dialog.css(".kept-list li").map { _1.text.squish }).to eq([ "A backup is taken first. If it fails, nothing moves", "PostgreSQL keeps running while its data is copied", "The old copy stays until you remove it" ])
      expect(dialog.at_css("button.btn").text).to eq("Move to orders")
      expect(dialog.at_css("#move_no_backup")).to be_nil

      post move_data_instance_path(db), params: { mount_move_request: { to: "orders" } }
      expect(response).to redirect_to(instance_path(db, tab: "disks"))
      run = Run.find_by!(job_type: "backup_now")
      expect(run.parameters).to include("move_to" => "orders")
      follow
      expect(holds("system_disk").first).to eq("PostgreSQL's data 41 GB Backing up before it moves to orders Details")
      expect(page.at_css("#grow_system_disk")).to be_present

      run.update_columns(state: "failed", failure_reason: "exit_status", finished_at: Time.current)
      tab
      expect(text("#data_move_failed")).to eq("The backup failed, so nothing moved. Details")
      expect(page.at_css("#move_postgres")).to be_present
      run.log_lines.create!(position: 1, stream: "console", text: "Failed: #{MountMoveRequest::NOT_OPENED}: Start db-1 first")
      tab
      expect(text("#data_move_failed")).to eq("The backup succeeded, but the move to orders wasn't opened. Details")
    end

    it "warns when there is no backup, and opens the change at once" do
      serving
      tab(dialog: "move")
      dump("mount-move-no-backup")
      expect(text("#move_no_backup")).to eq("db-1 has no backup.")
      expect(dialog.text).not_to include("A backup is taken first")
      post move_data_instance_path(db), params: { mount_move_request: { to: "orders" } }
      change = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(change))
      expect(flash[:notice]).to eq("Moving PostgreSQL's data to orders. It needs your approval once it is ready.")
      expect(change.data_move).to include("to" => "orders", "backup" => nil)
      tab
      expect(holds("system_disk").first).to eq("PostgreSQL's data 41 GB Moving to orders, getting ready Details")
      change.update_columns(state: "waiting_for_approval")
      tab
      expect(text("#postgres_data")).to eq("PostgreSQL's data 41 GB The move to orders is ready for your approval Review")
      expect(page.at_css("#grow_system_disk")).to be_present # one that waits holds nothing
    end

    it "asks for a disk, refuses one that is too small, and moves back to the system disk" do
      post move_data_instance_path(db)
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#disk_problems")).to eq("Choose a disk")
      post move_data_instance_path(db), params: { mount_move_request: { to: "logs" } }
      expect(text("#disk_problems")).to eq("logs is too small: it has 11 GB free, and this needs 46.1 GB")
      serving(volume: "orders")
      sample!("/", 10, 80)
      tab(dialog: "move")
      expect(dialog.css(".mm-to").first.text.squish).to eq("System disk 80 GB 70 GB free")
      expect(dialog.at_css("button.btn").text).to eq("Move to the system disk")
      post move_data_instance_path(db), params: { mount_move_request: { to: MountMoveRequest::SYSTEM_DISK } }
      expect(ChangeRequest.last.data_move).to include("from" => "orders", "to" => nil)
      expect(ChangeTitle.new(ChangeRequest.last).now).to eq("Move PostgreSQL's data to the system disk")
    end

    it "leaves the room to the instance's own check while it isn't measured" do
      SizeSample.delete_all
      PostgresRead.delete_all
      tab(dialog: "move")
      expect(dialog.css(".rm").map(&:text)).to eq([ "Not measured yet", "Not measured yet" ])
      expect(dialog.at_css("button.btn").text).to eq("Move")
      expect(dialog.at_css(".svc-db p").text).to eq("On the system disk.")
    end

    it "says how much it needs when no disk has the room" do
      sample!("/srv/orders", 72, 100)
      tab(dialog: "move")
      dump("mount-move-no-room")
      expect(text("#move_no_room")).to eq("It needs 46.1 GB free. Grow orders or add a volume first.")
      expect(dialog.at_css("button.btn")["disabled"]).to be_present
    end

    it "goes by the script's own rule for the room" do
      script = Rails.root.join("../ansible/roles/postgres/files/opw-postgres-move.py").read
      expect(script).to include("needed = max(size - have, 0) + size // 10 + GIGABYTE")
      # And by its words for how a move ended.
      expect(script).to include("PostgreSQL runs from {plan['from']} again, as before", "PostgreSQL #{DataMovePage::NOT_BACK} {", "PostgreSQL #{DataMovePage::NOT_THERE} {")
      expect(MountMoveRequest.needed(50 * gb)).to eq(56 * gb)
    end
  end

  describe "why it can't be done, in Move's place" do
    before { esxi! }

    def why
      tab(dialog: "move")
      expect(dialog).to be_nil
      expect(page.at_css("#move_postgres")).to be_nil
      text("#move_postgres_blocked")
    end

    it "says each in a few words, and refuses it by its address too" do
      open = ChangeRequest.create!(root: "shop", title: "Grow orders", kind: "volume_grow", volume_path: orders["path"], files: [ { "write" => values } ], state: "proposing", **ChangeRequest.requested_by(operator))
      expect(why).to eq("Finish the open change first")
      dump("mount-move-refused-change")
      expect(page.at_css("#move_postgres_blocked a")["href"]).to eq(change_request_path(open))
      post move_data_instance_path(db), params: { mount_move_request: { to: "orders" } }
      expect(text("#disk_problems")).to include("is still open")
      open.update!(state: "rejected")

      db.update!(power_state: "off")
      expect(why).to eq("Start db-1 first")
      dump("mount-move-refused-off")
      db.update!(power_state: "on")
      Volume.update_all(removed_at: Time.current)
      expect(why).to eq("No other disk to move to")
      dump("mount-move-refused-none")
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      expect(why).to eq("Runs this console: can't be moved")
      allow(MoveRequest).to receive(:console_vm?).and_return(false)
      InstanceService.update_all(state: "edited")
      expect(why).to eq("Can't be moved now: see Services")
    end
  end

  describe "its change's page" do
    def steps = page.css(".chg-run li").map { [ _1["class"], _1.at_css(".nm").children.map(&:text).join(" ").squish ] }

    it "says how far the copy is, then that PostgreSQL is stopped" do
      change = copying
      get change_request_path(change)
      dump("mount-move-change")
      expect(text("h1")).to eq("Moving PostgreSQL's data to orders")
      expect(text(".chg-meta")).to include("db-1 in shop")
      expect(steps).to eq([ [ "done", "Done: Final checks orders has room" ], [ "run", "In progress: Copy the data 18 of 41 GB. PostgreSQL is running" ], [ "wait", "Not started: Stop PostgreSQL" ],
                            [ "wait", "Not started: Copy the last changes" ], [ "wait", "Not started: Start PostgreSQL from orders" ] ])
      change.update!(state: "rejected")
      get change_request_path(stopped)
      dump("mount-move-change-stopped")
      expect(text("#change_notice .now")).to eq("PostgreSQL is stopped for the last changes.")
    end

    it "says how long it was stopped and where the old copy is, until that is removed" do
      change = moved!
      get change_request_path(change)
      dump("mount-move-change-done")
      expect(text("h1")).to eq("Moved PostgreSQL's data to orders")
      expect(steps.last).to eq([ "done", "Done: Start PostgreSQL from orders It was stopped for 34 seconds" ])
      expect(text("#old_copy")).to eq("The old copy is still on the system disk, 41 GB. Remove it once you no longer need it.")
      change.note_data_move!(kept: change.data_move["kept"].merge("removed_at" => Time.current.iso8601))
      get change_request_path(change)
      expect(page.at_css("#old_copy")).to be_nil
    end

    it "says that nothing moved when the copy failed, and tries again" do
      change = copied!(steps!(move!(state: "failed", failure: "db-1 stopped answering during the copy.", again: true), [ "final_checks", "done", 8 ], [ "copy_data", "running", 400 ]), 18 * gb)
      get change_request_path(change)
      dump("mount-move-change-failed")
      expect(text("h1")).to eq("Couldn't copy PostgreSQL's data")
      expect(text("#change_notice")).to eq("Nothing moved. PostgreSQL still runs from the system disk. db-1 stopped answering during the copy. Try again Reject Checks it again, then asks you to approve.")
      expect(steps[1]).to eq([ "fail", "Failed: Copy the data 18 of 41 GB" ])
      tab
      expect(text("#data_move_failed")).to eq("The move to orders failed. Nothing moved. PostgreSQL still runs from the system disk. Details")
      expect(page.at_css("#move_postgres")).to be_present
    end

    {
      "went back" => [ "orders ran out of room. PostgreSQL runs from /opt/postgres/data again, as before.", "Nothing moved. PostgreSQL runs from the system disk again.", "Failed: Copy the last changes PostgreSQL was stopped for 1m 10s" ],
      "lost the instance" => [ "db-1 stopped answering during the move. The move ends there by itself: try again to see how it ended.", "It isn't known yet how it ended. PostgreSQL runs from the system disk or orders.", "Failed: Copy the last changes" ],
      "couldn't start again where it was" => [ "orders ran out of room. Then PostgreSQL couldn't be started again from /opt/postgres/data (no). Its data is there, whole.", "PostgreSQL may be stopped. Its data is on the system disk, whole.", "Failed: Copy the last changes" ],
      "went wrong twice" => [ "orders ran out of room. Then Docker doesn't start.", "PostgreSQL may be stopped. Its data is on the system disk or orders.", "Failed: Copy the last changes" ]
    }.each do |what, (failure, now, step)|
      it "says where the data is after a move that #{what}" do
        change = steps!(move!(state: "failed", merge_sha: "e" * 40, failure:), [ "final_checks", "done", 8 ], [ "copy_data", "done", 843 ], [ "stop_service", "done", 18 ], [ "copy_changes", "running", 52 ])
        serving(backups, volume: "orders") # as main has it
        get change_request_path(change)
        dump("mount-move-change-failed-stopped") if what == "went back"
        expect(text("h1")).to eq("Couldn't copy the last changes")
        expect(text("#change_notice .now")).to eq(now)
        expect(steps[3].last).to eq(step)
        tab
        expect(holds("system_disk").join).to include("PostgreSQL's data 41 GB Finish the open change first")
        expect(holds("volume_#{volume('orders').id}")).to be_empty
      end
    end

    it "says that the data is on the new disk when PostgreSQL couldn't be started there" do
      change = steps!(move!(state: "failed", merge_sha: "e" * 40, failure: "PostgreSQL couldn't be started from /srv/orders/postgresql/17 (no). Its data is there, whole."), [ "stop_service", "done", 4 ], [ "start_moved", "running", 9 ])
      get change_request_path(change)
      expect(text("#change_notice .now")).to eq("PostgreSQL may be stopped. Its data is on orders, whole.")
      tab
      expect(holds("volume_#{volume('orders').id}").first).to start_with("PostgreSQL's data 41 GB")
    end

    it "says that it moved when only the rest failed" do
      change = steps!(move!(state: "failed", merge_sha: "e" * 40, failure: "Ansible didn't finish on db-1", move: { "moved" => { "at" => Time.current.iso8601 } }), [ "copy_data", "done", 1 ], [ "start_moved", "running", 3 ])
      get change_request_path(change)
      expect(text("h1")).to eq("Move PostgreSQL's data to orders didn't finish")
      expect(text("#change_notice .now")).to eq("PostgreSQL's data moved: it runs from orders. The rest didn't finish.")
      tab
      expect(holds("volume_#{volume('orders').id}").first).to start_with("PostgreSQL's data 41 GB")
      change.update_columns(failure: nil)
      allow_any_instance_of(ChangeRequest).to receive(:start_lost?).and_return(true) # rubocop:disable RSpec/AnyInstance
      tab
      expect(text("#data_move_failed")).to start_with("The console lost track of the move: it may be done already.")
    end
  end

  describe "the old copy" do
    before { esxi! }

    it "is listed on its disk, and removed once that is confirmed, in a run of its own" do
      change = moved!
      tab
      dump("mount-move-after")
      expect(holds("system_disk")).to eq([ "Docker's data", "Old copy of PostgreSQL's data 41 GB Remove" ])
      orders_id = "volume_#{volume('orders').id}"
      expect(holds(orders_id)).to eq([ "PostgreSQL's data 41 GB Move" ])
      expect(text("##{orders_id} .disk-card-act")).to eq("Grow In use: can't detach")
      tab(dialog: "remove_copy", copy: change.id)
      dump("mount-move-remove")
      expect(dialog.at_css("h2").text).to eq("Remove the old copy?")
      expect(dialog.css("p").map { _1.text.squish }).to eq([ "41 GB on the system disk, from before the move on 24 December. It can't be brought back.", "PostgreSQL runs from orders and keeps running." ])

      post remove_old_copy_instance_path(db, change_id: change.id)
      run = Run.find_by!(job_type: "old_copy")
      follow
      expect(holds("system_disk").last).to eq("Old copy of PostgreSQL's data 41 GB Removing Details")
      post remove_old_copy_instance_path(db, change_id: change.id)
      expect(flash[:alert]).to eq("An old copy is being removed already.")
      run.update_columns(state: "failed", failure_reason: "check_failed", finished_at: Time.current)
      tab
      expect(text("#system_disk .holds-said")).to eq("It wasn't removed. Details")
      run.log_lines.create!(position: 1, stream: "console", text: "Failed: The old copy wasn't removed: PostgreSQL doesn't answer from orders.")
      tab
      expect(text("#system_disk .holds-said")).to eq("The old copy wasn't removed: PostgreSQL doesn't answer from orders. Details")
      expect(page.at_css("#remove_copy_#{change.id}")).to be_present
      change.note_data_move!(kept: { "removed_at" => Time.current.iso8601 })
      post remove_old_copy_instance_path(db, change_id: change.id)
      expect(flash[:notice]).to eq("That old copy is gone already.")
    end

    it "is listed and removed when no change here made it" do
      db.update!(old_copies: [ { "id" => 31, "path" => "/srv/logs/postgresql/17.moved-31", "bytes" => 3 * gb, "kept_at" => Time.utc(2026, 11, 2).to_i } ])
      tab
      logs_id = "volume_#{volume('logs').id}"
      expect(holds(logs_id)).to eq([ "Old copy of PostgreSQL's data 3 GB Remove" ])
      expect(text("##{logs_id} .disk-card-act")).to eq("Grow In use: can't detach")
      tab(dialog: "remove_copy", copy: "found_31")
      expect(dialog.css("p").map { _1.text.squish }).to eq([ "3 GB on logs, from before the move on 2 November. It can't be brought back.", "PostgreSQL runs from the system disk and keeps running." ])
      post remove_old_copy_instance_path(db, change_id: "found_31")
      expect(Run.find_by!(job_type: "old_copy").parameters).to include("found_copy" => 31).and(satisfy { !_1.key?("change_request") })
      tab
      expect(holds(logs_id)).to eq([ "Old copy of PostgreSQL's data 3 GB Removing Details" ])
      serving({}, volume: nil)
      InstanceService.last.update!(services: { "docker" => {} })
      Run.where(job_type: "old_copy").destroy_all
      tab(dialog: "remove_copy", copy: "found_31")
      expect(dialog.css("p").size).to eq(1) # no PostgreSQL there to speak of
    end

    it "waits while its instance is off" do
      change = moved!
      db.update!(power_state: "off")
      tab(dialog: "remove_copy", copy: change.id)
      expect(dialog).to be_nil
      expect(holds("system_disk").last).to eq("Old copy of PostgreSQL's data 41 GB Start db-1 first")
      post remove_old_copy_instance_path(db, change_id: change.id)
      expect(flash[:alert]).to eq("Nothing was removed: Start db-1 first.")
    end
  end

  describe "while it moves" do
    let(:waits) { ->(change) { "PostgreSQL's data is moving to another disk on db-1 (change ##{change.id}): try again once that's done." } }

    it "says how far it is on the data's own line, and offers nothing else" do
      change = copying
      tab
      dump("mount-move-moving")
      expect(text("#postgres_data")).to eq("PostgreSQL's data 41 GB Moving to orders, 18 of 41 GB copied Details")
      expect(page.css(".disk-cards .bs, .disk-cards .bo, #reboot_open, #reboot_blocked")).to be_empty
      expect(page.css("turbo-cable-stream-source").map { Turbo::StreamsChannel.verified_stream_name(_1["signed-stream-name"]) }).to include("change:#{change.id}:steps")
      esxi!
      tab("settings")
      expect(text("#restart_blocked")).to eq("Reboot after the data move")
      get instances_path
      dump("mount-move-instances")
      expect(page.at_css(".tn .sta").text.squish).to include("Change under way Moving PostgreSQL's data to orders")
      change.update!(state: "rejected")
      stopped
      tab
      expect(text("#postgres_data")).to eq("PostgreSQL's data 41 GB Moving to orders, PostgreSQL is stopped Details")
    end

    it "says what it does beside its steps under the copy: checking it, or waiting for a container" do
      change = copying
      doing = ->(what) { change.apply_run.log_lines.create!(position: change.apply_run.log_lines.maximum(:position) + 1, stream: "out", text: %(    "msg": #{"OP_WORKS_POSTGRES_MOVING #{{ doing: what }.to_json}".to_json})) }
      said = lambda do
        get change_request_path(change)
        step = text("#step_copy_data .nm small")
        tab
        [ step, text("#postgres_data .mv") ]
      end
      doing.("comparing")
      expect(said.()).to eq([ "Checking the copy. PostgreSQL is running", "Moving to orders, checking the copy" ])
      tab("postgres")
      expect(text("#data_moving small")).to eq("Checking the copy. PostgreSQL is running. Restores and settings wait until it is done.")
      doing.("waiting")
      expect(said.()).to eq([ "Waiting for a container that uses PostgreSQL. PostgreSQL is running", "Moving to orders, waiting for a container that uses PostgreSQL" ])
      change.note_data_move!(found: change.data_move["found"].merge("waits_for" => %w[web-run]))
      expect(said.()).to eq([ "Waiting for web-run. PostgreSQL is running", "Moving to orders, waiting for web-run" ])
      change.apply_run.log_lines.create!(position: 9, stream: "out", text: %(    "msg": "OP_WORKS_POSTGRES_MOVING {oops"))
      expect(Runs::DataMove.doing(change.apply_run)).to be_nil
    end

    it "says it on PostgreSQL's tab, whose actions wait" do
      change = copying
      tab("postgres")
      dump("mount-move-postgres")
      expect(text("#data_moving")).to eq("Its data is moving to orders 18 of 41 GB copied. PostgreSQL is running. Restores and settings wait until it is done. Details")
      expect(page.css(".tab .bs").map { _1.text.squish }).to eq([ "Refresh" ]).or be_empty
      expect(page.css("#pg_upgrade, #remove_postgres, #edit_postgres")).to be_empty
      change.update!(state: "rejected")
      stopped
      tab("postgres", dialog: "restore")
      dump("mount-move-postgres-stopped")
      expect(text("#data_moving")).to eq("PostgreSQL is stopped Copying the last changes. It starts again from orders in a moment. Details")
      expect(page.at_css("dialog[open]")).to be_nil
    end

    it "refuses the rest by its address: disks, a backup, a restore, maintenance, an upgrade, a reboot" do
      change = copying
      why = waits.(change)
      allow(Integration).to receive(:for).and_wrap_original { |original, name| name == "backup_bucket" ? instance_double(Integration, set_up?: true, settings: { "bucket" => "example" }) : original.call(name) }
      posted = lambda do |path, **params|
        expect { post path, params: }.not_to(change { [ Run.count, ChangeRequest.count ] })
        flash[:alert] || text("#disk_problems")
      end
      expect(posted.(grow_disk_instance_path(db), resize_request: { disk_gb: 120 })).to eq(why)
      expect(posted.(grow_attached_volume_instance_path(db, volume_id: volume("orders").id), volume_change_request: { size_gb: 200 })).to eq(why)
      expect(posted.(add_volume_instance_path(db), volume_request: { name: "media", size_gb: 10 })).to eq(why)
      expect(posted.(grow_filesystem_instance_path(db))).to eq("Its filesystem wasn't grown: #{why}")
      expect(posted.(mount_volumes_path(db))).to eq("The volumes step wasn't started: #{why}")
      expect(posted.(back_up_now_instance_path(db))).to eq("Nothing was backed up: #{why}")
      expect(posted.(test_restore_instance_path(db))).to eq("Nothing was started: #{why}")
      expect(posted.(restore_instance_path(db), restore: { database: "shop" })).to eq("Nothing was restored: #{why}")
      expect(posted.(maintain_postgres_instance_path(db), maintenance: { action: "vacuum", database: "shop", scope: "database" })).to eq("Nothing was run: #{why}")
      expect(Runs::PostgresUpgradeJob.refusal(db)).to eq(why)
      esxi!
      expect(RebootRequest.new(instance: db).stop.short).to eq("Reboot after [the data move]")
    end
  end

  # Main names the new place, and the data is normally still in the old one.
  describe "after it stopped" do
    let(:change) { steps!(move!(state: "failed", merge_sha: "e" * 40, merged_at: 10.minutes.ago, failure: "The move was cut off on db-1, and its data is where it was."), [ "copy_data", "done", 9 ], [ "stop_service", "running", 9 ]) }
    let(:why) { "The move of PostgreSQL's data on db-1 stopped (change ##{change.id}): finish it first." }

    before { change }

    it "holds a restore, an upgrade and maintenance, and says so in their place" do
      esxi!
      tab("postgres")
      expect(page.css(".act-why").map { _1.text.squish }.uniq).to eq([ "Finish the move first" ])
      expect(page.at_css("#pg_restore")).to be_nil
      expect(Runs::PostgresUpgradeJob.refusal(db)).to eq(why)
      expect(DataMoveHold.refusal("shop", "db-1", stopped: true)).to eq(why)
    end

    it "is tried again or moved back, never rejected" do
      serving(backups, volume: "orders") # as main has it
      get change_request_path(change)
      dump("mount-move-change-back")
      expect(page.css("#change_notice button").map(&:text)).to eq([ "Try again", "Cancel the move" ])
      expect(steps_shown).to eq([ [ "Final checks", "done" ], [ "Copy the data", "done" ], [ "Stop PostgreSQL", "fail" ], [ "Copy the last changes", "wait" ], [ "Start PostgreSQL from orders", "wait" ] ])
      expect(change.reject!(actor: operator)).to be(false)
      change.update_columns(state: "waiting_for_approval", plan_run_id: Run.last.id)
      get change_request_path(change)
      expect(page.at_css("#reject_change")).to be_nil
      expect(text("#move_started")).to eq("It has started, so it can't be rejected.")
      change.update_columns(state: "failed")
      post move_data_instance_path(db), params: { mount_move_request: { to: MountMoveRequest::SYSTEM_DISK } } # as the button sends it, with no backup first
      back = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(back))
      expect(back.data_move).to include("from" => "orders", "to" => nil)
      expect(change.reload).to have_attributes(state: "superseded", superseded_by: back)
    end

    it "is cancelled in a change that says so, on every page, while the data stays listed where it is" do
      serving(backups, volume: "orders")
      cancel = MountMoveRequest.new(instance: db, to: nil).submit!(actor: operator)
      expect(cancel.data_move["cancels"]).to eq(change.id)
      get change_request_path(change)
      expect(text("#change_replaced")).to include("Cancel moving PostgreSQL's data to orders, change ##{cancel.id}, takes its place once it is applied.")
      get change_request_path(cancel)
      expect(text("h1")).to eq("Cancel moving PostgreSQL's data to orders")
      get activity_path
      expect(response.body).to include("Cancel moving PostgreSQL&#39;s data to orders")
      { "proposing" => "Cancelling the move to orders, getting ready Details", "waiting_for_approval" => "Cancelling the move to orders is ready for your approval Review" }.each do |state, words|
        cancel.update_columns(state:)
        tab
        expect(text("#postgres_data")).to eq("PostgreSQL's data 41 GB #{words}")
        expect(page.at_css("#system_disk #postgres_data")).to be_present # though main names orders
        expect(DataMoveHold.refusal("shop", "db-1", stopped: true)).to eq("The move of PostgreSQL's data on db-1 stopped (change ##{cancel.id}): finish it first.")
        expect(DataMoveHold.refusal("shop", "db-1")).to be_nil
      end

      run = Run.create!(job_type: "service_apply", root: "shop", state: "running", started_at: Time.current, parameters: { "tenant" => "shop", "change_request" => cancel.id }, **Run.starter_columns(operator))
      cancel.update_columns(state: "applying", merge_sha: "f" * 40, merged_at: Time.current, approved_plan_hash: "f" * 64, approved_head_sha: "d" * 40, apply_run_id: run.id)
      steps!(cancel, [ "final_checks", "done", 3 ], [ "update_services", "running", 4 ])
      get change_request_path(cancel)
      expect(text("h1")).to eq("Cancelling moving PostgreSQL's data to orders")
      expect(steps_shown.map(&:first)).to eq([ "Final checks", "Update db-1's services" ])
      tab
      expect(text("#system_disk #postgres_data")).to eq("PostgreSQL's data 41 GB Cancelling the move to orders Details")
      expect(DataMoveHold.refusal("shop", "db-1")).to eq("The move of PostgreSQL's data is being cancelled on db-1 (change ##{cancel.id}): try again once that's done.")
      tab("postgres")
      expect(text("#data_moving")).to eq("The move of its data to orders is being cancelled PostgreSQL is running. Restores and settings wait until it is done. Details")

      run.update_columns(state: "failed", failure_reason: "exit_status", finished_at: Time.current)
      cancel.update_columns(state: "failed", failure: "Ansible didn't finish on db-1")
      get change_request_path(cancel)
      expect(text("#change_notice .now")).to eq("It isn't known yet how it ended. PostgreSQL runs from orders or the system disk.")
      cancel.note_data_move!(seen: true) # its check found it there
      get change_request_path(cancel)
      expect(text("#change_notice .now")).to eq("PostgreSQL runs from the system disk, as before.")
      expect(page.css("#change_notice button").map(&:text)).to eq([ "Try again" ])
      tab
      expect(text("#data_move_failed")).to eq("Cancelling the move to orders failed. PostgreSQL runs from the system disk, as before. Details")
    end

    it "says that it isn't known how it ended when the worker stopped after the merge, before the first step" do
      change.steps.each(&:destroy!)
      change.update!(failure: "The worker stopped before this finished")
      change.note_data_move!(trying: true)
      get change_request_path(change)
      expect(text("#change_notice .now")).to eq("It isn't known yet how it ended. PostgreSQL runs from the system disk or orders.")
    end

    it "holds every volume and every other services change, whatever became of its cancel" do
      serving(backups, volume: "orders")
      detach = -> { VolumeChangeRequest.new(action: "detach", volume_id: volume("logs").id) }
      edit = -> { ServicesRequest.new(instance: db, services: { "docker" => {} }).refusal }
      cancel = MountMoveRequest.new(instance: db, to: nil).submit!(actor: operator)
      cancel.update_columns(state: "waiting_for_approval")
      cancel.failed!(from: "waiting_for_approval", message: "its check broke") # as one that can be tried again
      cancel.update_columns(pr_number: 43, replan_head_sha: "d" * 40)
      expect(change.reload).to have_attributes(state: "failed", superseded_by: nil)
      expect(detach.().refusal).to be_present
      tab
      expect(text("#volume_#{volume('logs').id} .disk-card-act")).to eq("Grow Finish the open change first")

      # Even were no change of the file open.
      change.update_columns(state: "superseded", superseded_by_id: cancel.id)
      words = "The move of PostgreSQL's data on db-1 isn't finished (change ##{cancel.id}): "
      expect(detach.().refusal).to eq("#{words}no volume of its can be detached until it is")
      expect(detach.().short_refusal).to eq("Finish the move of its data first")
      expect(edit.()).to eq("#{words}finish it, or cancel it, first.")
      opened = ChangeRequest.new(kind: "volume_detach", root: "shop", target_path: db.instance_file, volume_path: orders["path"], files: [])
      expect(opened.volume_in_use).to eq("#{words}no volume of its can be detached until it is. Reject this change.")
      opened = ChangeRequest.new(kind: "volume_delete", root: "shop", target_path: db.instance_file, volume_path: orders["path"], files: [ { "write" => values } ])
      expect(opened.volume_in_use).to start_with("#{words}no volume of its can be deleted until it is.")

      change.update_columns(state: "failed", superseded_by_id: nil)
      expect(cancel.reload.plan_again!(actor: operator)).to be(true)
      expect(change.reload).to have_attributes(state: "superseded", superseded_by: cancel)
      cancel.failed!(from: "proposing", message: "its check broke")
      cancel.update_columns(replan_head_sha: "d" * 40)
      expect(change.reload.plan_again!(actor: operator)).to be(true)
      expect(cancel.reload.plan_again!(actor: operator)).to be(false) # the move is tried again meanwhile
    end

    it "ends with its instance's retire, so that another of its name starts clean" do
      cancel = MountMoveRequest.new(instance: db, to: nil).submit!(actor: operator)
      cancel.failed!(from: "proposing", message: "it can't be reached")
      change.note_data_move!(kept: { path: "/opt/postgres/data.moved-1", bytes: 1 })
      retire = ChangeRequest.new(kind: "retire", root: "shop", title: "Retire db-1", target_path: db.instance_file, files: [ { "delete" => db.instance_file } ], state: "applied", **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
      ChangeRequest.end_moves_of!(retire, actor: Audit::SYSTEM)
      expect([ change, cancel ].map(&:reload)).to all(have_attributes(state: "superseded", superseded_by: retire))
      expect(ChangeRequest.pending.where(target_path: change.target_path)).to be_empty
      expect([ ChangeRequest.unfinished_move(db), DataMoveHold.unfinished("shop", "db-1"), ServicesRequest.new(instance: db).refusal ]).to eq([ nil, nil, nil ])
      expect(ChangeRequest.kept_copies(db)).to be_empty
    end

    it "can be cancelled while it waits for approval again" do
      change.update_columns(state: "waiting_for_approval", plan_run_id: Run.last.id)
      get change_request_path(change)
      expect(page.css("#move_back button").map(&:text)).to eq([ "Cancel the move" ])
    end

    describe "and its instance can't be reached" do
      def read!(line, type: "postgres_read", **parameters)
        run = Run.create!(job_type: type, root: "shop", state: "failed", failure_reason: "check_failed", finished_at: Time.current, parameters: { "tenant" => "shop", "instance" => "db-1", **parameters }, **Run.starter_columns(operator))
        [ "$ ansible-playbook x.yml --limit db-1.example.net", "fatal: [db-1.example.net]: #{line}", "db-1.example.net : ok=0 changed=0 unreachable=1 failed=0 skipped=0" ].each.with_index(1) { |text, i| run.log_lines.create!(position: i, stream: i == 1 ? "console" : "out", text:) }
        run
      end

      def retire = RetireRequest.new(instance: db)

      before { read!('UNREACHABLE! => {"msg": "Failed to connect to the host via ssh: timed out"}') }

      it "can be retired, once told that the data may be on either disk" do
        expect(retire.blocked).to be_nil
        tab("settings", dialog: "retire")
        dump("mount-move-retire")
        said = page.css("dialog[open] .svc-db > p").map { _1.text.squish }
        expect(said.first(2)).to eq([ "The move of PostgreSQL's data didn't finish. The data may be on the system disk, which is deleted, or on orders, which is kept.", "Removes db-1 and its system disk. This can't be undone." ])
        expect(text("#retire_kept")).to include("Volumes: orders, logs")
        post retire_instance_path(db), params: { confirm_name: "db-1" }
        opened = ChangeRequest.find_by!(kind: "retire")
        expect(opened.files.last["volumes"]["volumes"].map { _1["name"] }).to eq(%w[orders logs])
      end

      it "can't once it answers, while the move is applied, or when only sudo or its disk is the trouble; nor is it rebuilt" do
        expect(RebuildRequest.new(instance: db).send(:blocked_by_unfinished_move)).to be_present
        words = "The move of PostgreSQL's data on db-1 isn't finished (change ##{change.id}): finish it, or move it back, first."
        Run.create!(job_type: "size_check", root: "shop", state: "succeeded", finished_at: 1.second.from_now, parameters: { "tenant" => "shop", "instance" => "db-1" }, **Run.starter_columns(operator))
        expect(retire.refusal).to eq(words)
        tab("settings")
        expect(text("#retire")).to include("Finish the open change first").or include("Finish the move of its data first")
        read!('FAILED! => {"msg": "Missing sudo password"}').update_columns(finished_at: 2.seconds.from_now)
        expect(retire.refusal).to eq(words)

        # What tried last to go on with it counts as well.
        read!('UNREACHABLE! => {"msg": "No route to host"}', type: "service_propose", "change_request" => change.id).update_columns(finished_at: 3.seconds.from_now)
        expect(retire.blocked).to be_nil
        change.update_columns(state: "applying")
        expect(retire.refusal).to eq(words)
      end

      it "can when it is off" do
        Run.where(job_type: "postgres_read").destroy_all
        expect(retire.refusal).to be_present
        db.update!(power_state: "off")
        expect(retire.blocked).to be_nil
      end
    end

    it "is moved back once the data is on the new disk, as any move: with room and a backup first" do
      serving(backups, volume: "orders")
      change.note_data_move!(moved: { at: Time.current.iso8601 })
      get change_request_path(change)
      expect(page.css("#change_notice button").map(&:text)).to eq([ "Try again", "Move back" ])
      post move_data_instance_path(db), params: { mount_move_request: { to: MountMoveRequest::SYSTEM_DISK } }
      expect(text("#disk_problems")).to eq("System disk is too small: it has 28 GB free, and this needs 46.1 GB")
      sample!("/", 10, 80)
      post move_data_instance_path(db), params: { mount_move_request: { to: MountMoveRequest::SYSTEM_DISK } }
      expect(Run.find_by!(job_type: "backup_now").parameters).to include("move_to" => MountMoveRequest::SYSTEM_DISK)
    end

    it "keeps its steps in one order in every state" do
      names = [ "Final checks", "Copy the data", "Stop PostgreSQL", "Copy the last changes", "Start PostgreSQL from orders" ]
      [ %w[applying running], %w[failed running], %w[applied done] ].each do |state, step|
        change.update_columns(state:)
        change.apply_run.update_columns(state: { "applying" => "running", "applied" => "succeeded" }.fetch(state, "failed"), failure_reason: ("refused" if state == "failed"), finished_at: (Time.current if state != "applying"))
        %w[final_checks copy_data stop_service copy_changes start_moved].each_with_index do |name, i|
          ChangeStep.where(change_request: change).delete_all
          steps!(change, [ name, step, 3 ])
          get change_request_path(change)
          expect(steps_shown.map(&:first)).to eq(state == "applied" ? names.first(i + 1) : names)
          expect(steps_shown.first(i).map(&:last).uniq - [ "done" ]).to be_empty
        end
      end
    end

    it "lets through what may help: more room, another volume, a backup, a reboot, and trying it again" do
      expect(DataMoveHold.refusal("shop", "db-1")).to be_nil
      expect(ResizeRequest.new(instance: db, disk_only: true).blocked).to be_nil
      expect(VolumeChangeRequest.new(action: "grow", volume_id: volume("orders").id).refusal).to be_nil
      expect(VolumeRequest.new(action: "add", instance_id: db.id, name: "media", size_gb: 10)).to be_valid
      esxi!
      expect(RebootRequest.new(instance: db).stop).to be_nil
      expect(change.plan_again?).to be(true)
      expect(MountMoveRequest.new(instance: db, to: nil)).to be_valid # back to where it was
      tab
      expect(page.at_css("#add_volume")).to be_present
      expect(page.at_css("#grow_system_disk")).to be_present
    end
  end
end

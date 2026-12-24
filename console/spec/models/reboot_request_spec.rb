require "rails_helper"

# What stops a reboot (INSTANCE-REBOOT, "What blocks it"): every row, in the words in the button's place, the dialog's and
# the run's, for the button, the post and the worker, which counts only what was there before its own run.
RSpec.describe RebootRequest do
  let(:operator) { create(:operator) }
  let!(:tenant) { new_tenant!("app", posture: "public", root_written: true, interface_identifier: "opt8") }
  let!(:web) { instance!("web-1") }
  let!(:db) { instance!("db-1") }
  let(:values) { { "num_cpus" => 1, "memory_mb" => 1024, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "network" => "tenant", "image_ovf" => "/rails/storage/images/a/a.ova" } }

  before { Integration.transaction { Integration.for("vsphere").change!(settings: { server: "esxi.lan", user: "svc-console" }, secret: "vsphere-#{'p' * 20}", actor: operator) } }

  def instance!(name, tenant: "app", **attributes)
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", observed_at: Time.current, **attributes)
  end

  def run!(type, instance: "web-1", root: "app", state: "running", **parameters)
    Run.create!(job_type: type, state:, root:, parameters: { "tenant" => root, "instance" => instance, **parameters.stringify_keys }.compact, **Run.starter_columns(operator))
  end

  def change!(kind, name: "web-1", files: [ { "write" => values.merge("name" => name) } ], root: "app", state: "applying", **attributes)
    attributes = { plan_hash: "p" * 64, head_sha: "b" * 40, approved_plan_hash: "p" * 64, approved_head_sha: "b" * 40, approved_by_label: operator.email, approved_at: Time.current }.merge(attributes) if state == "applying"
    ChangeRequest.create!(root:, kind:, title: "#{kind.humanize} #{name}", state:, files:, **ChangeRequest.requested_by(operator), **attributes)
  end

  # An apply of the change past its wait: it had its turn on the roots.
  def applying!(change, type: "apply", turn: change.roots)
    run!(type, root: change.root, instance: nil, change_request: change.id).tap { _1.update_columns(turn_roots: turn) }
  end

  def stop(instance = web, **) = described_class.new(instance: instance.reload, **).stop

  # Each: [in the button's place, where its link goes, the dialog's words, the run's].
  def expect_stop(short, target, message, why, instance: web)
    expect(stop(instance)).to have_attributes(short:, target:, message:, why:)
    request = described_class.new(instance:)
    expect(request.submit!(actor: operator)).to be_nil # the same on the post
    expect(request.errors[:base]).to eq([ message ])
    expect(Reboot.on([ instance.tenant ])).to be_empty
    expect(AuditEvent.where(action: "instance.reboot_requested")).to be_empty
  end

  it "is stopped by nothing, for a protected or a hand-written instance either, and one whose power isn't known" do
    expect(stop).to be_nil
    web.update!(protected: true, address: %(module.apps["web-1"]), power_state: nil)
    expect(stop).to be_nil
    expect(described_class.new(instance: web).submit!(actor: operator)).to have_attributes(job_type: "reboot", state: "queued", parameters: { "tenant" => "app", "instance" => "web-1" })
  end

  it "waits for each run that writes on it, queued or running, and no other instance's" do
    { "services_restart" => "services restart", "runner_restart" => "runner restart", "volumes" => "volume setup", "system_disk" => "disk grow", "old_copy" => "removal of an old copy", "postgres_maintenance" => "PostgreSQL maintenance",
      "postgres_upgrade" => "PostgreSQL update" }.each do |type, noun|
      %w[queued running].each do |state|
        run = run!(type, state:)
        expect_stop("Reboot after [the #{noun}]", run, "The #{noun} is still running. Reboot web-1 when that's done.", "the #{noun} is running")
        expect(stop(db)).to be_nil
        run.update_columns(state: "succeeded")
      end
    end
    expect(stop).to be_nil
  end

  it "waits for a services change, linked to the change, and for a first install" do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    change = change!("services", files: [ { "services" => { "name" => "web-1", "services" => { "docker" => {} } } } ])
    run = run!("service_apply", instance: nil, state: "queued", change_request: change.id)
    expect_stop("Reboot after [the services change]", change, "The services change is still running. Reboot web-1 when that's done.", "the services change is running")
    expect(stop(db)).to be_nil # its own key, and no Terraform
    run.update_columns(state: "failed", failure_reason: "error")

    install = run!("service_install", instance: nil, change_request: change!("request", state: "applied").id)
    expect_stop("Reboot after [the services change]", install, "The services change is still running. Reboot web-1 when that's done.", "the services change is running")
  end

  it "waits for a backup, a restore or a restore test, and for its rebuild's backup" do
    { "backup_now" => "backup", "restore" => "restore", "restore_test" => "restore test" }.each do |type, noun|
      run = run!(type)
      expect_stop("Reboot after [the #{noun}]", run, "The #{noun} is still running. Reboot web-1 when that's done.", "the #{noun} is running")
      run.update_columns(state: "succeeded")
    end
    run!("backup_now", rebuild: RebuildRequest::GATE)
    expect(RebuildRequest.hold_refusal(web)).to be_present
    expect(stop.short).to eq("Reboot after [the backup]")
  end

  it "waits for an apply past its wait on its root, its own or another instance's, but not one that still waits" do
    { "resize" => %w[resized resize], "rebuild" => %w[rebuilt rebuild], "request" => %w[created creation] }.each do |kind, (doing, noun)|
      change = kind == "rebuild" ? change!(kind, id: 9_001, files: [ { "write" => values.merge("name" => "web-1", "rebuild" => "9001", "image_ovf" => "/rails/storage/images/a/a.ova", "mac_address" => "00:50:56:00:00:09") } ]) : change!(kind)
      waiting = run!("apply", instance: nil, state: "running", change_request: change.id)
      expect(stop).to be_nil
      waiting.update_columns(turn_roots: [ "app" ])
      expect_stop("Reboot after [the #{noun}]", change, "web-1 is being #{doing}. Reboot it when that's done.", "the #{noun} is running")
      expect_stop("Reboot after [web-1's #{noun}]", change, "web-1 is being #{doing}. Reboot db-1 when that's done.", "web-1's #{noun} is running", instance: db)
      waiting.update_columns(state: "succeeded")
      change.update_columns(state: "applied")
    end
    expect(stop).to be_nil
  end

  it "waits for a change of the root that is about no one instance, and for a tunnel's" do
    volumes = change!("volume_grow", files: [ { "volumes" => { "name" => "web-old", "volumes" => [ { "name" => "data", "size_gb" => 20, "path" => "volumes/web-old/data.vmdk" } ] } } ], volume_path: "volumes/web-old/data.vmdk")
    run = applying!(volumes)
    expect_stop("Reboot after [the volume change]", volumes, "The volume change is still running. Reboot web-1 when that's done.", "the volume change is running")
    run.update_columns(state: "succeeded")

    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    tunnel = change!("services", name: "db-1", files: [ { "services" => { "name" => "db-1", "services" => { "docker" => {} } } } ])
    applying!(tunnel, type: "service_apply", turn: [ "app" ])
    expect_stop("Reboot after [db-1's services change]", tunnel, "db-1's services change is still running. Reboot web-1 when that's done.", "db-1's services change is running")
  end

  it "waits for a move that holds its tenant's root, whichever instance moves" do
    move = change!("resize", name: "db-1", state: "failed", merge_sha: "c" * 40, merged_at: 1.hour.ago)
    move.update_columns(kind: "move")
    RootHold.create!(change_request: move, root: "tf-config/tenants/app", held_at: Time.current)
    expect_stop("Reboot after [db-1's move]", move, "db-1 is being moved. Reboot web-1 when that's done.", "db-1's move is running")
    expect_stop("Reboot after [the move]", move, "db-1 is being moved. Reboot it when that's done.", "the move is running", instance: db)
    expect(stop(instance!("lb-1", tenant: "legacy/fleet"))).to be_nil
  end

  # Not a kind yet (INSTANCE-RENAME): its file has the new name, while the instance has the old one.
  it "waits for a rename, its own by either name" do
    rename = Struct.new(:kind, :target_path, :instance_name, :renamed_from).new("rename", "tf-config/tenants/app/instance_web-2.tf", "web-2", "web-1")
    board = instance_double(RebootBoard, retired?: false, vsphere?: true, change_on: rename)
    expect(stop(board:)).to have_attributes(short: "Reboot after [the rename]", message: "web-1 is being renamed. Reboot it when that's done.")
    expect(stop(db, board:).short).to eq("Reboot after [web-2's rename]")
  end

  it "can't be off or suspended, as last read; the worker reads that live instead" do
    { "off" => "Powered off", "suspended" => "Suspended" }.each do |state, words|
      web.update!(power_state: state)
      expect_stop("#{words}: can't reboot", nil, "web-1 is #{words.downcase}.", "it is #{words.downcase}")
    end
    expect(stop(place: run!("reboot", state: "queued"))).to be_nil
  end

  it "never reboots the console's own instance, which config/console.yml names" do
    vm = console_vm_in!
    console = instance!(vm[:name], tenant: vm[:tenant])
    words = "Runs this console: reboot it in ESXi"
    expect_stop(words, nil, "#{console.name} runs this console: reboot it in ESXi.", "it runs this console", instance: console)
    expect(stop(console, place: run!("reboot", instance: vm[:name], root: vm[:tenant])).short).to eq(words) # on the worker too
  end

  # So that the refusal can't quietly stop matching: the instance config/console.yml names is in the repository. In the
  # tenant it names, or, between its move by hand and the change of config/console.yml that follows, in another.
  it "names a console instance that exists in the repository" do
    vm = Rails.configuration.x.console[:console_vm]
    files = Rails.root.join("..").glob("tf-config/{projects,tenants}/*/instance_console.tf")
    expect(vm[:name]).to eq("console")
    expect(files.size).to eq(1)
    expect(files.sole.read).to match(/^module "console" \{/)
    moved = files.sole.dirname.join("import_console.tf")
    expect(files.sole.to_s).to end_with(Generated::Writer.path_for(vm[:tenant], vm[:name])) unless moved.exist?
  end

  it "needs an instance that is there: created, and not being removed, as the Settings cards say it" do
    web.update!(in_state: false)
    expect_stop("Not created yet", nil, "web-1 isn't created yet.", "it isn't created yet")
    web.update!(in_state: true, in_git: false)
    expect_stop("Already being removed", nil, "web-1 is being removed.", "it is being removed")

    web.update!(in_git: true)
    retire = change!("retire", files: [ { "delete" => "tf-config/tenants/app/instance_web-1.tf" } ], state: "failed", merge_sha: "d" * 40, merged_at: 1.minute.from_now)
    expect_stop("[Finish the open change] first", retire, "web-1 is being removed.", "it is being removed")
    retire.update_columns(state: "applied")
    expect_stop("[Already being removed]", retire, "web-1 is being removed.", "it is being removed")
    expect(stop(db)).to be_nil
  end

  it "needs the ESXi host set up" do
    Integration.for("vsphere").destroy!
    expect_stop("Set up the [ESXi host] first", :integrations, "Set up the ESXi host first.", "the ESXi host isn't set up")
  end

  it "isn't stopped by reads, checks or a change that waits for approval" do
    RebootBoard::READS.each { |type| run!(type) }
    run!("plan", instance: nil)
    change!("resize", state: "waiting_for_approval")
    expect(stop).to be_nil
    expect(RebootBoard.new.read_before(described_class.new(instance: web).submit!(actor: operator))).to be_present
    expect(RebootBoard.new.read_before(described_class.new(instance: db).submit!(actor: operator))).to be_nil
  end

  it "is one at a time, and waits for a look at the last one" do
    first = described_class.new(instance: web).submit!(actor: operator)
    expect(stop).to have_attributes(short: "Reboot after [the reboot]", target: first)
    expect(described_class.new(instance: web).submit!(actor: operator)).to be_nil
    expect(described_class.new(instance: db).submit!(actor: operator)).to be_present # reboots don't exclude each other
    first.update_columns(parameters: first.parameters.merge("look_only" => true))
    expect(stop.short).to eq("Reboot after [the check]")
  end

  it "counts on the worker only what started before it took its place" do
    earlier = run!("services_restart", state: "queued")
    place = run!("reboot")
    expect(stop(place:).why).to eq("the services restart is running")
    earlier.update_columns(state: "succeeded")
    [ *RebootBoard::WRITERS.keys - %w[service_apply service_install], *RebootBoard::COPIES.keys ].each { |type| run!(type, state: "queued") }
    run!("apply", instance: nil, change_request: change!("resize").id) # approved since, and parked for it
    expect(stop(place:)).to be_nil
  end

  it "reads a whole page's instances with as many queries as one's" do
    count = lambda do |instances|
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      board = RebootBoard.new
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { instances.each { described_class.new(instance: _1, board:).stop } }
      queries
    end
    more = (2..9).map { instance!("web-#{_1}") }
    expect(count.([ web, db, *more ])).to eq(count.([ web ]))
  end

  describe "what goes down with it" do
    def services!(name, services, tenant: "app") = InstanceService.create!(tenant:, name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)

    def route(hostname, vm) = { "hostname" => hostname, "vm" => vm, "port" => 443, "scheme" => "https" }

    it "is every hostname a tunnel sends to it, from any tenant, and all of its own tunnel's" do
      services!("db-1", { "cloudflare_tunnel" => { "routes" => [ route("www.example.net", "web-1"), route("db.example.net", "db-1") ] } })
      services!("lb-1", { "cloudflare_tunnel" => { "routes" => [ route("app.example.net", "web-1") ] } }, tenant: "legacy/fleet")
      services!("web-1", { "docker" => {} })
      expect(described_class.new(instance: web)).to have_attributes(routed_hostnames: %w[app.example.net www.example.net], tunnel_hostnames: [], job_running?: false)
      expect(described_class.new(instance: db)).to have_attributes(routed_hostnames: [], tunnel_hostnames: %w[db.example.net www.example.net])
    end

    it "is a GitHub job, when one ran as its runner was last read" do
      read = RunnerRead.create!(tenant: "app", name: "web-1", state: "busy", read_at: 1.minute.ago)
      expect(described_class.new(instance: web)).to be_job_running
      read.update!(state: "online")
      expect(described_class.new(instance: web)).not_to be_job_running
    end
  end
end

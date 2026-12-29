require "rails_helper"

# A volume's Detach through its propose, apply and reject runs (VOLUME-DELETE-ATTACHED; owner, 2026-12-23), against
# stand-ins for git, Terraform and GitHub, a host that has the VMs an example gives it (FakeDisks) and a guest
# (FakeVolumeGuest). db-1 has data at unit 1 and logs at unit 2; logs is detached. No host is reached.
RSpec.describe "Detach runs" do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let(:approved_sha) { "b" * 40 }
  let(:path) { "volumes/db-1/logs.vmdk" }
  let(:file) { "[datastore1] volumes/db-1/logs.vmdk" }
  let(:system) { FakeDisks.disk(0, "[datastore1] db-1/db-1.vmdk") }
  let(:data_disk) { FakeDisks.disk(1, "[datastore1] volumes/db-1/data.vmdk") }
  let(:logs_disk) { FakeDisks.disk(2, file) }
  let(:data) { { "name" => "data", "size_gb" => 100, "unit" => 1, "path" => "volumes/db-1/data.vmdk" } }
  let(:logs) { { "name" => "logs", "size_gb" => 10, "unit" => 2, "path" => path } }
  let(:values) do
    { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 60, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "disk_uuid" => true,
      "image_ovf" => "/rails/storage/images/debian13.ova" }
  end
  let(:files) { [ { "write" => values.merge("volumes" => [ data ]) }, { "volumes" => { "name" => "db-1", "volumes" => [ logs.except("unit") ] } } ] }
  let(:host) { FakeDisks.new.tap { |fake| fake.vm!("db-1", system, data_disk, logs_disk) } }
  let(:guest) { FakeVolumeGuest.new }
  let!(:checks) { stub_ci(ci_passed) }
  let!(:merge) { stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: json) }
  let(:change) { approved }

  before do
    answer("fetch_head", approved_sha)
    allow(VsphereDisks).to receive(:new).and_return(host)
    allow(Runs::VolumeAnsible).to receive(:new).and_return(guest)
    host.on_take_off = -> { plan_json(nothing) }
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, power_state: "on")
    pull
    plan_json(detach_plan)
    kept_on_main!
  end

  # Main once it is merged: db-1's file without the volume, and its volumes file with it.
  def kept_on_main!(attached: [ data ], kept: [ logs.except("unit") ], at: "files")
    own = Generated::InstanceFile.new(tenant: "legacy/fleet", **values.merge("volumes" => attached).symbolize_keys)
    left = Generated::VolumesFile.new(tenant: "legacy/fleet", name: "db-1", volumes: [ logs.except("unit") ])
    FileUtils.mkdir_p(fake.join(at, own.path).dirname)
    fake.join(at, own.path).write(own.content)
    kept.any? ? fake.join(at, left.path).write(left.content) : FileUtils.rm_f(fake.join(at, left.path))
  end

  def service_on_logs!
    services = Generated::ServicesFile.new(tenant: "legacy/fleet", name: "db-1", services: { "docker" => {}, "postgres" => { "app_user" => "app", "app_databases" => %w[app], "app_password" => { "secret" => "APP_PASSWORD" }, "data_volume" => "logs" } }, catalog: ServiceCatalog.new(Rails.root.join("..")))
    fake.join("files", services.path).write(services.content)
    FileUtils.mkdir_p(fake.join("files/ansible"))
    FileUtils.cp_r(Rails.root.join("../ansible/roles"), fake.join("files/ansible"))
  end

  def json = { "Content-Type" => "application/json" }

  def pull(**values)
    body = { merged: false, state: "open", mergeable: true, base: { ref: "main" }, head: { sha: approved_sha, ref: "console/change-1", repo: { full_name: "hostilecity/op-works" } } }.deep_merge(values)
    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: body.to_json, headers: json)
  end

  def merged_by_hand(head: approved_sha) = pull(merged: true, state: "closed", merge_commit_sha: merge_sha, head: { sha: head })

  def github_down = stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_timeout

  def disk(name, unit, at) = { "label" => (unit.zero? ? "disk0" : "volume-#{name}"), "size" => (60 if unit.zero?), "unit_number" => unit, "attach" => !unit.zero?, "path" => (unit.zero? ? "db-1/db-1.vmdk" : "volumes/db-1/#{name}.vmdk"),
                               "uuid" => "uuid-#{at}", "key" => 2000 + at, "device_address" => "scsi:0:#{at}", "storage_policy_id" => "" }

  # db-1's root: its VM's disks before and after, as an instance created from an image has them planned.
  def detach_plan(before: [ disk("", 0, 0), disk("data", 1, 1), disk("logs", 2, 2) ], after: [ disk("", 0, 0), disk("data", 1, 1) ], vm: {}, extra: [], id: "vm-1")
    held = { "id" => id, "name" => "db-1", "power_state" => "on", "num_cpus" => 2, "memory" => 4096, "disk" => before, "ovf_deploy" => [ { "local_ovf_path" => "/rails/storage/images/debian13.ova" } ] }
    change = { "address" => "module.db-1.vsphere_virtual_machine.this", "module_address" => "module.db-1", "mode" => "managed", "type" => "vsphere_virtual_machine",
               "change" => { "actions" => %w[update], "before" => held, "after" => held.merge("disk" => after, **vm), "after_unknown" => {} } }
    volume = { "address" => "vsphere_virtual_disk.db-1_logs", "mode" => "managed", "type" => "vsphere_virtual_disk", "values" => { "vmdk_path" => path, "size" => 10, "type" => "thin" } }
    root = { "resources" => [ volume ], "child_modules" => [ { "address" => "module.db-1", "resources" => [ { "address" => change["address"], "mode" => "managed", "type" => "vsphere_virtual_machine", "values" => held } ] } ] }
    { "format_version" => "1.2", "configuration" => { "root_module" => { "module_calls" => { "db-1" => { "source" => "../../modules/vm" } } } }, "prior_state" => { "values" => { "root_module" => root } },
      "planned_values" => { "root_module" => root }, "resource_changes" => [ change, *extra ] }
  end

  def nothing = detach_plan.merge("resource_changes" => [])

  def other = { "address" => "module.lb.cloudflare_record.this[0]", "module_address" => "module.lb", "mode" => "managed", "type" => "cloudflare_record", "change" => { "actions" => %w[update] } }

  def approved(**columns)
    fingerprint = Runs::TerraformPlan.new(detach_plan).fingerprint
    made = ChangeRequest.create!(root: "legacy/fleet", title: "Detach volume logs from db-1 in fleet", state: "waiting_for_approval", plan_hash: fingerprint, head_sha: approved_sha, base_sha: main_sha, pr_number: 42,
                                 branch: "console/change-1", kind: "volume_detach", volume_path: path, files:, detach_facts: { "vm" => "vm-1", "unit" => 2 }, **ChangeRequest.requested_by(operator), **columns)
    expect(made.approve!(actor: operator, plan_hash: fingerprint)).to be_truthy
    made
  end

  def apply!
    answer("head", change.reload.merged? ? merge_sha : main_sha)
    Runs::ApplyJob.perform_now(change.apply_run.id)
    change.reload
  end

  # Try again, and the apply it goes on with when the approval stands.
  def try_again!(main: main_sha)
    expect(change.reload.plan_again!(actor: operator)).to be(true)
    answer("head", change.merged? ? merge_sha : main)
    answer("branch_head", approved_sha)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
    change.reload.applying? ? apply! : change
  end

  def reject!
    expect(change.reload.reject!(actor: operator)).to be_truthy
    expect(change).to be_rejecting
    Runs::PullCloseJob.perform_now(Run.where(job_type: "pull_close").last.id)
    change.reload
  end

  # The worker died in the middle of the change: its run ended without its job.
  def died(**columns)
    change.apply_run.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current)
    change.update_columns(state: "failed", failure: "interrupted", touched_at: Time.current, **columns)
    change
  end

  # As main has it, with the root held, once GitHub merged.
  def merged!(step, unmounted: true)
    died(merge_sha:, merged_at: Time.current, detach_step: step, detach_facts: change.detach_facts.merge("unmounted" => (true if unmounted), "proven" => (true if unmounted)).compact)
    RootHold.take!(change, change.held_roots)
    guest.mounted = !unmounted
  end

  def page = ChangePage.new(change.reload)

  def says = [ page.headline, page.notice&.now, page.notice&.why ]

  def held? = RootHold.on([ "legacy/fleet" ]).present?

  def off? = host.vms["db-1"].disks == [ system, data_disk ]

  it "checks, unmounts, merges, proves it again and takes the one disk off, with nothing applied but an empty plan", :records_steps do
    expect(apply!).to have_attributes(state: "applied", merge_sha:, detach_step: "detached", failure: nil)
    expect(guest.calls).to eq([ [ :unmount, "--prove" ], [ :unmount, "--prove", "--again" ] ])
    expect([ off?, held?, change.unmounted? ]).to eq([ true, false, false ])
    expect(host.calls.count(:take_off)).to eq(1)
    expect(tool_calls("terraform", "apply").size).to eq(1) # the last plan, which changes nothing
    expect(lines(change.apply_run)).to include("db-1 has #{path} once, at unit 2, with no snapshot.", "Unmounted logs on db-1. It isn't mounted anywhere on db-1 any more.",
                                               "Took #{path} off db-1. Its file is kept.")
    expect(steps_of(change)).to eq([ "final_checks done", "unmount_volume done", "detach_volume done" ])
    expect(says).to eq([ "Detached volume logs from db-1", nil, nil ])
    expect(Run.where(job_type: "plan").count).to eq(1)
  end

  it "never applies a plan that changes anything, before or after" do
    host.on_take_off = -> { plan_json(detach_plan(extra: [ other ])) }
    expect(apply!.state).to eq("applied")
    expect(lines(change.apply_run)).to include(match(/\ATerraform would change something else now .* wasn't applied\.\z/))
    expect(tool_calls("terraform", "apply")).to be_empty
  end

  it "ends all the same when the last plan can't be made" do
    host.on_take_off = -> { answer("plan_exit", "1") }
    expect(apply!.state).to eq("applied")
    expect(lines(change.apply_run)).to include(match(/\ATerraform's last plan couldn't be made \(terraform plan exited with status 1\)/))
  end

  describe "before the merge" do
    def nothing_done(why)
      expect(change).to have_attributes(state: "failed", merge_sha: nil, detach_step: nil, touched_at: nil, plan_again?: true, detach_rejectable?: true)
      expect(says.drop(1)).to eq([ "Nothing was done.", why ])
      expect([ guest.calls, held?, off? ]).to eq([ [], false, false ])
      expect(merge).not_to have_been_requested
    end

    it "stops with nothing touched when a final check fails" do
      { -> { host.vm!("db-1", system, data_disk, logs_disk, power: "poweredOff") } => "Start db-1 first, then try again",
        -> { host.vm!("db-1", system, data_disk, logs_disk, snapshots: true) } => "Remove db-1's snapshot in ESXi, then try again",
        -> { host.vm!("db-1", system, data_disk, logs_disk, id: "vm-2") } => "db-1 isn't the VM it was: it was made again since",
        -> { host.vm!("db-1", system, data_disk) } => "db-1 has 0 disks with #{file}, not one",
        -> { host.vms = {} } => "vSphere has no VM called db-1",
        -> { host.unread = [ "web-9" ] } => "vSphere can't say which disks web-9 has. Look at that in ESXi, then try again",
        -> { host.vm!("web-9", system, logs_disk, id: "vm-9") } => "web-9 has logs now. Take it off there in ESXi, then try again",
        -> { host.errors[:machine] = VsphereGuestinfo::Error.new("the host answered HTTP 503: busy") } => "vSphere said: busy",
        -> { plan_json(detach_plan(extra: [ other ])) } => "The plan would also update module.lb.cloudflare_record.this[0]. Finish the other change first, then try again",
        -> { plan_json(detach_plan(before: [ disk("", 0, 0), disk("data", 1, 1), disk("logs", 3, 2) ])) } => "db-1 was made again, or its disks were moved, since this was approved: try again",
        -> { plan_json(detach_plan(id: "vm-2")) } => "db-1 was made again, or its disks were moved, since this was approved: try again" }.each do |wrong, why|
        host.vms = {}
        host.vm!("db-1", system, data_disk, logs_disk)
        host.unread = []
        host.errors = {}
        plan_json(detach_plan)
        change.update_columns(state: "applying", failure: nil)
        change.apply_run.update_columns(state: "queued", failure_reason: nil, finished_at: nil)
        wrong.call
        apply!
        host.vm!("db-1", system, data_disk, logs_disk)
        nothing_done(why)
      end
    end

    it "stops when the last ESXi host test found a way to ask, and the account may not take disks off" do
      Integration.for("vsphere").update_columns(last_check_state: "passed", last_checked_at: Time.current, check_results: [ { "ok" => true, "text" => "x", "remove_disk" => { "held" => "yes", "way" => "instance" } } ])
      allow_any_instance_of(Integrations::Checks::Vsphere).to receive(:remove_disk?).with("instance", "db-1").and_return(false) # rubocop:disable RSpec/AnyInstance
      apply!
      nothing_done("The console's ESXi user needs the permission to remove disks: add it, then try again")
    end

    it "stops on the console's own instance" do
      allow(MoveRequest).to receive(:console_named?).with("legacy/fleet", "db-1").and_return(true)
      apply!
      nothing_done("db-1 runs the console: a volume can't be detached from it")
    end

    it "holds the root's lock from the final checks until the disk is off" do
      held = false
      allow(Runs::TerraformLock).to receive(:hold).with("legacy/fleet").and_wrap_original { |hold, root, &work| hold.call(root) { (held = true) && work.call.tap { held = false } } }
      seen = {}
      allow(host).to receive(:machine).and_wrap_original { |read, *args| (seen[:checks] = held) && read.call(*args) }
      guest.before_unmount = -> { seen[:unmount] = held }
      host.on_take_off = -> { (seen[:off] = held) && plan_json(nothing) }
      expect(apply!.state).to eq("applied")
      expect(seen).to eq(checks: true, unmount: true, off: true)
    end

    it "mounts the volume again when a later change takes a stopped one's place" do
      guest.mounts = false
      guest.says = [ "couldn't unmount /srv/logs: something still uses it" ]
      apply!
      expect(change).to have_attributes(state: "failed", unmounted?: true)
      later = ChangeRequest.create!(root: "legacy/fleet", title: "Later", kind: "volume_detach", volume_path: path, files:, state: "proposing", **ChangeRequest.requested_by(operator))
      change.superseded!(by: later, actor: operator)
      expect(change.reload).to have_attributes(state: "superseded", unmounted?: false)
      expect(change.mount_run).to eq(Run.find_by!(job_type: "volumes", root: "legacy/fleet"))
    end

    it "can't be approved while a service has data on the volume" do
      waiting = change.tap { _1.update_columns(state: "waiting_for_approval") }
      InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", services: { "docker" => {}, "postgres" => { "data_volume" => "logs" } }, commit_sha: main_sha, synced_at: Time.current)
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: main_sha)
      expect(waiting.volume_in_use).to include("PostgreSQL", "Reject this change.")
      expect(waiting.approve!(actor: operator, plan_hash: waiting.plan_hash)).to be(false)
    end

    it "stops when a service's data is on the volume on main" do
      service_on_logs!
      apply!
      nothing_done("PostgreSQL data directory is on /srv/logs: it can't be detached while a service uses it")
    end

    it "waits for approval of the new plan when something else changed it" do
      plan_json(detach_plan(before: [ disk("", 0, 0), disk("data", 1, 1), disk("logs", 2, 2) ].each { _1["io_reservation"] = 1 }, after: [ disk("", 0, 0), disk("data", 1, 1) ].each { _1["io_reservation"] = 1 }))
      expect(apply!).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil, head_sha: approved_sha, merge_sha: nil, touched_at: nil)
      expect(guest.calls).to be_empty
    end

    it "waits for the instance's own runs, parked, and gives up after half an hour" do
      run = Run.create!(job_type: "services_restart", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1" }, root: "legacy/fleet", state: "running", started_at: Time.current, heartbeat_at: Time.current, **Run.starter_columns(operator))
      apply!
      expect(change).to have_attributes(state: "applying", apply_wait: "runs")
      expect(page.progress).to eq("Waiting for db-1's services restart run to end first.")
      change.apply_run.update_columns(ci_wait: change.apply_run.ci_wait.merge("since" => 31.minutes.ago.iso8601), parked_until: 1.second.ago)
      apply!
      nothing_done("db-1's services restart run didn't end in 30 minutes: try again once it has")
      run.update_columns(state: "succeeded", finished_at: Time.current)
      expect(try_again!.state).to eq("waiting_for_approval")
    end

    # A services change of db-1, approved after the Detach.
    def services_change!(*more, move: nil, **columns)
      services = { "name" => "db-1", "content" => "postgres: {}\n", "move" => move }.compact
      made = ChangeRequest.new(root: "legacy/fleet", kind: "services", title: "Change db-1's services", state: "applying", target_path: "tf-config/projects/fleet/instance_db-1.services.yml", approved_plan_hash: "e" * 64,
                               approved_head_sha: approved_sha, branch: "console/change-1", files: [ { "services" => services }, *more ], **columns, **ChangeRequest.requested_by(operator))
      made.save!(validate: false)
      run = Run.create!(job_type: "service_apply", root: "legacy/fleet", state: "queued", queued_job_id: SecureRandom.uuid, parameters: { "tenant" => "legacy/fleet", "change_request" => made.id }, **Run.starter_columns(operator))
      made.update_columns(apply_run_id: run.id)
      run
    end

    # Looks once, and parks.
    def looks!(run)
      Runs::ServiceApplyJob.perform_now(run.id)
      expect(run.reload).to be_parked
      run.ci_wait["said"]
    end

    it "doesn't wait for a change of the instance's tunnel that waits for it" do
      detach = change.apply_run
      tunnel = services_change!({ "tunnel" => { "name" => "db-1", "routes" => [] } })
      apply!
      expect(change).to have_attributes(state: "applying", apply_wait: "runs") # that one hasn't looked yet
      expect(looks!(tunnel)).to eq("Waiting for #{detach.reload.title}, started earlier, to end first.")
      travel_to(detach.parked_until) { expect(apply!).to have_attributes(state: "applied", detach_step: "detached") }
      expect(tunnel.reload).to be_parked
    end

    it "doesn't wait for one that opens rules behind another apply that waits for it, unless that one goes on" do
      detach = change.apply_run
      move = ChangeRequest.new(root: "shop", source_root: "legacy/fleet", kind: "move", title: "Move web-1", state: "applying", target_path: "tf-config/tenants/shop/instance_web-1.tf", approved_plan_hash: "e" * 64, files: [], **ChangeRequest.requested_by(operator))
      move.save!(validate: false)
      between = Run.create!(job_type: "apply", root: "shop", state: "running", parameters: { "root" => "shop", "change_request" => move.id }, heartbeat_at: Time.current, **Run.starter_columns(operator))
      opens = services_change!(reach: { "rules" => [ { "tenant" => "fleet", "alias" => "Docker_Hub", "ports" => "443", "protocol" => "TCP" } ] })
      opens.update_columns(state: "running", parked_until: 1.minute.from_now, heartbeat_at: Time.current)
      apply!
      expect(change).to have_attributes(state: "applying", apply_wait: "runs")
      between.update_columns(parked_until: 1.minute.from_now)
      travel_to(detach.reload.parked_until) { expect(apply!.state).to eq("applied") }
    end

    it "doesn't wait for a move of the instance's data that waits for its turn to end" do
      moving = services_change!(move: { "service" => "postgres", "input" => "data_volume", "from" => "data", "to" => "logs" })
      apply!
      expect(change).to have_attributes(state: "applying", apply_wait: "runs")
      expect(looks!(moving)).to eq("Waiting for change ##{change.id} on db-1 to end first.")
      travel_to(change.apply_run.parked_until) { expect(apply!.apply_wait).to be_nil }
      expect(guest.calls.first).to eq([ :unmount, "--prove" ])
    end

    it "says who still uses the volume, mounts it again and merges nothing", :records_steps do
      guest.says = "/srv/logs was unmounted, but it is still mounted for the container app-web"
      apply!
      expect(guest.calls).to eq([ [ :unmount, "--prove" ], [ :mount, { "name" => "logs", "unit" => 2 } ] ])
      expect(says).to eq([ "Couldn't unmount logs", "logs is still attached to db-1.", "The container app-web still uses it." ])
      expect(change).to have_attributes(state: "failed", merge_sha: nil, detach_step: nil, unmounted?: false, detach_rejectable?: true)
      expect(page.detach.beside).to eq("Stop app-web first.")
      expect(steps_of(change)).to eq([ "final_checks done", "unmount_volume running" ])
      expect(lines(change.apply_run)).to include("Mounted logs on db-1 again. Nothing was merged or taken off.")
      expect([ guest.mounted, held?, off? ]).to eq([ true, false, false ])
      expect(merge).not_to have_been_requested
    end

    it "gives the script's other reasons" do
      { "/srv/logs on the system disk, under the volume, isn't empty: left alone. Unmount" => "Empty /srv/logs on the system disk first",
        "couldn't unmount /srv/logs: the process backup (81) still uses it" => "The process backup (81) still uses it.",
        "/srv/logs was unmounted, but the process tail (9) still has files open on it" => "The process tail (9) still uses it.",
        "couldn't unmount /srv/logs: something still uses it" => "Something still uses it.",
        "/srv/logs was unmounted, but something still has its disk, and it couldn't be found" => "/srv/logs was unmounted, but something still has its disk, and it couldn't be found" }.each do |said, why|
        change.update_columns(state: "applying", failure: nil, touched_at: nil)
        change.apply_run.update_columns(state: "queued", failure_reason: nil, finished_at: nil)
        guest.says = said
        apply!
        expect(says.drop(1)).to eq([ "logs is still attached to db-1.", why ])
      end
    end

    it "touches nothing when nobody gets into the instance" do
      guest.reach = false
      apply!
      expect(guest.calls).to eq([ [ :unmount, "--prove" ] ])
      expect(change).to have_attributes(touched_at: nil, detach_step: nil, unmounted?: false)
      expect(says.drop(1)).to eq([ "Nothing was done.", "Can't reach db-1: check that it's on and that its address is right." ])
    end

    it "says when it couldn't mount the volume again" do
      guest.says = "couldn't unmount /srv/logs: something still uses it"
      guest.mounts = false
      apply!
      expect(says[1]).to eq("logs is still attached to db-1, but not mounted.")
      expect(change).to have_attributes(unmounted?: true, detach_step: "unmounted")
      expect(try_again!.failure).to eq("Couldn't mount logs again: read the log, then try again")
      expect(change).to have_attributes(state: "failed", plan_again?: true, detach_rejectable?: true)
      guest.mounts = true
      guest.says = nil
      expect(try_again!).to have_attributes(state: "waiting_for_approval", unmounted?: false, approved_plan_hash: nil)
    end

    it "says so too when the mount couldn't even be started" do
      guest.says = "couldn't unmount /srv/logs: something still uses it"
      allow(guest).to receive(:mount).and_raise(Runs::Failure.new("refused", "the inventory has no host for db-1"))
      apply!
      expect(says.drop(1)).to eq([ "logs is still attached to db-1, but not mounted.", "Something still uses it." ])
      expect(lines(change.apply_run)).to include("Couldn't mount logs on db-1 again: the inventory has no host for db-1")
    end

    it "parks, with nothing touched, when another run starts on the instance during the final checks" do
      run = Run.create!(job_type: "volumes", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1" }, root: "legacy/fleet", state: "queued", **Run.starter_columns(operator))
      allow(Runs::DetachBlock).to receive(:going).and_return([], [ run ])
      apply!
      expect(change).to have_attributes(state: "applying", apply_wait: "runs", touched_at: nil, detach_step: nil)
      expect(guest.calls).to be_empty
      allow(Runs::DetachBlock).to receive(:going).and_return([])
      change.apply_run.update_columns(parked_until: 1.second.ago)
      expect(apply!.state).to eq("applied")
    end

    it "mounts the volume again when CI or the merge stops it after the unmount" do
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 405, body: { message: "no" }.to_json, headers: json)
      apply!
      expect(change).to have_attributes(state: "waiting_for_approval", merge_sha: nil, unmounted?: false, detach_step: nil, approved_plan_hash: nil)
      expect(change.failure).to include("GitHub refused to merge pull request #42")
      expect([ guest.mounted, held? ]).to eq([ true, false ])
    end

    it "keeps the hold when the merge's answer was lost, and asks GitHub when it is tried again" do
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 502, body: "")
      apply!
      expect(change).to have_attributes(state: "failed", merge_sha: nil, unmounted?: false)
      expect([ guest.mounted, held? ]).to eq([ true, true ])
      expect(try_again!).to have_attributes(state: "waiting_for_approval", merge_sha: nil) # it wasn't merged
      expect(held?).to be(false)
    end

    it "asks for approval again when it is tried again, whatever step it died at, and mounts the volume first" do
      { nil => false, "unmounting" => true, "unmounted" => true, "merging" => true }.each do |step, unmounted|
        guest.calls.clear
        guest.mounted = !unmounted
        change.update_columns(state: "applying", approved_plan_hash: change.plan_hash, approved_head_sha: approved_sha, approved_at: Time.current)
        died(detach_step: step, detach_facts: { "vm" => "vm-1", "unit" => 2, **({ "unmounted" => true } if unmounted).to_h })
        expect(says[1]).to eq(unmounted ? "logs may not be mounted on db-1." : "logs is still attached to db-1.")
        expect(try_again!).to have_attributes(state: "waiting_for_approval", detach_step: nil, unmounted?: false, approved_at: nil), step.inspect
        expect([ guest.mounted, guest.calls.map(&:first) ]).to eq([ true, unmounted ? [ :mount ] : [] ])
        expect(change.detach_facts).to eq("vm" => "vm-1", "unit" => 2)
      end
    end

    # Its own commit's plan would undo what was applied since.
    it "is planned merged with main as it is now when it is tried again" do
      died
      expect(try_again!(main: "e" * 40)).to have_attributes(state: "waiting_for_approval", head_sha: approved_sha, base_sha: "e" * 40)
      expect(tool_calls("git").map { _1["args"].first(3) }).to include([ "checkout", "--detach", "e" * 40 ], [ "merge", "--no-commit", "--no-ff" ])
    end

    it "ends when its pull request was closed or can't merge, and a volumes run mounts the volume" do
      died(detach_step: "unmounted", detach_facts: { "vm" => "vm-1", "unit" => 2, "unmounted" => true })
      pull(state: "closed")
      expect(try_again!).to have_attributes(state: "failed", plan_again?: false, unmounted?: false, detach_step: nil)
      expect(Run.where(job_type: "volumes").sole.parameters).to eq("tenant" => "legacy/fleet", "instance" => "db-1")
    end

    it "does nothing while GitHub can't be reached" do
      died(detach_step: "unmounted", detach_facts: { "vm" => "vm-1", "unit" => 2, "unmounted" => true })
      github_down
      expect(try_again!).to have_attributes(state: "failed", failure: "GitHub can't be reached. Nothing was done. Try again later", unmounted?: true, plan_again?: true)
      expect(reject!).to have_attributes(state: "failed", detach_rejectable?: true, failure: start_with("GitHub can't be reached"))
      expect(guest.calls).to be_empty
      expect(Run.where(job_type: "volumes")).to be_empty
    end
  end

  describe "merged on GitHub by hand" do
    it "goes on under the approval, asked before anything else" do
      merged_by_hand
      expect(apply!).to have_attributes(state: "applied", merge_sha:)
      expect(merge).not_to have_been_requested
      expect(guest.calls).to eq([ [ :unmount, "--prove" ] ]) # it hadn't unmounted it
      expect([ off?, held? ]).to eq([ true, false ])
    end

    it "is recorded even when another change takes the root's hold at that very moment" do
      RootHold.create!(change_request: ChangeRequest.create!(root: "legacy/fleet", title: "Resize", kind: "resize", state: "failed", files: [ { "write" => values.merge("name" => "web-1") } ], **ChangeRequest.requested_by(operator)),
                       root: Tenants::Roots.path("legacy/fleet"), held_at: Time.current)
      allow(RootHold).to receive(:on).and_return(nil)
      expect(change.detach_merged!(merge_sha, head: approved_sha)).to be(true)
      expect(change.reload).to have_attributes(merge_sha:, root_holds: [])
    end

    it "at another commit asks for an approval before anything is touched" do
      merged_by_hand(head: "d" * 40)
      expect(apply!).to have_attributes(state: "failed", merge_sha:, approved_plan_hash: nil, failure: "Pull request #42 was merged on GitHub at another commit than you approved")
      expect([ held?, guest.calls, says[1] ]).to eq([ true, [], "logs is still attached to db-1." ])
      expect(try_again!).to have_attributes(state: "waiting_for_approval", head_sha: merge_sha)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be_truthy
      expect(apply!.state).to eq("applied")
    end

    describe "with no approval that stands" do
      before { died(approved_plan_hash: nil, approved_head_sha: nil) && merged_by_hand }

      it "asks for that disk on that VM, whatever else a plan would change" do
        plan_json(detach_plan(extra: [ other ]))
        expect(try_again!(main: merge_sha)).to have_attributes(state: "waiting_for_approval", merge_sha:, head_sha: merge_sha, detach_facts: { "vm" => "vm-1", "unit" => 2 })
        expect([ says[1], held?, guest.calls ]).to eq([ "It was merged on GitHub without your approval.", true, [] ])
        expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be_truthy
        expect(apply!.state).to eq("applied")
        expect([ off?, held? ]).to eq([ true, false ])
      end

      it "is over when no VM has the disk any more" do
        host.vm!("db-1", system, data_disk)
        plan_json(detach_plan(extra: [ other ]))
        expect(try_again!).to have_attributes(state: "applied", merge_sha:, detach_step: "detached", failure: nil)
        expect([ held?, guest.calls, tool_calls("terraform") ]).to eq([ false, [], [] ])
        expect(Run.where(job_type: "plan", root: "legacy/fleet").count).to eq(1)
        expect(page.status).to eq([ "ok", "Done" ])
      end

      it "is over then though the datastore can't be read" do
        host.vm!("db-1", system, data_disk)
        host.errors[:file?] = VsphereGuestinfo::Error.new("the host answered HTTP 503: busy")
        expect(try_again!).to have_attributes(state: "applied", failure: nil)
        expect(held?).to be(false)
      end

      it "asks nothing while main has the volume on the instance, or nowhere" do
        kept_on_main!(attached: [ data, logs ])
        expect(try_again!).to have_attributes(state: "failed", failure: "Main still has logs on db-1. Put main right, then try again")
        kept_on_main!(kept: [])
        expect(try_again!).to have_attributes(state: "failed", failure: "Main doesn't have logs any more, so its file could be deleted. Put it back in main, then try again")
        expect(guest.calls).to be_empty
      end

      it "stops when vSphere has the disk on the instance, then has no such instance" do
        allow(host).to receive(:machine).and_return(nil)
        expect(try_again!.failure).to eq("vSphere's answers about db-1 differ: try again")
      end
    end

    it "stops when a service's data is on the volume, before it is unmounted" do
      service_on_logs!
      merged_by_hand
      expect(apply!.failure).to eq("PostgreSQL data directory is on /srv/logs: it can't be detached while a service uses it. Change that on main, or take logs off db-1 in ESXi, then try again")
      expect([ guest.calls, off?, held? ]).to eq([ [], false, true ])
      # The merged commit still has it; main doesn't any more.
      later = Generated::ServicesFile.new(tenant: "legacy/fleet", name: "db-1", services: { "docker" => {} }, catalog: ServiceCatalog.new(Rails.root.join("..")))
      FileUtils.mkdir_p(fake.join("latest", later.path).dirname)
      fake.join("latest", later.path).write(later.content)
      expect(try_again!.state).to eq("applied")
      expect(off?).to be(true)
    end

    it "doesn't take an instance that is off for one this change unmounted it on" do
      merged_by_hand
      host.vm!("db-1", system, data_disk, logs_disk, power: "poweredOff")
      expect(apply!.failure).to eq("Start db-1 first, then try again. If it can't start, take logs off it in ESXi, then try again")
      expect([ guest.calls, host.calls.include?(:take_off) ]).to eq([ [], false ])
      host.vm!("db-1", system, data_disk, logs_disk)
      expect(try_again!.state).to eq("applied")
    end

    it "found when it is tried again, after a stop, goes on and unmounts the volume again" do
      guest.says = [ "couldn't unmount /srv/logs: something still uses it" ]
      apply!
      merged_by_hand
      expect(try_again!).to have_attributes(state: "applied", merge_sha:)
      expect(guest.calls.last).to eq([ :unmount, "--prove" ])
    end

    it "waits for another change that holds the root, and still says it is merged" do
      died
      move = ChangeRequest.new(root: "legacy/fleet", title: "Rename web", kind: "resize", state: "failed", files: [ { "write" => values.merge("name" => "web-1") } ], **ChangeRequest.requested_by(operator)).tap(&:save!)
      RootHold.take!(move, [ "legacy/fleet" ])
      merged_by_hand
      expect(try_again!).to have_attributes(state: "failed", merge_sha:, failure: include("is held by"))
      RootHold.release!(move)
      expect(try_again!.state).to eq("applied")
    end

    it "can't be rejected any more: found by the Reject, or between its question and its close" do
      [ -> { merged_by_hand }, lambda do
        pull
        stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/issues/42/comments").to_return(status: 201, body: "{}", headers: json)
        stub_request(:get, %r{/issues/42/comments}).to_return(status: 200, body: "[]", headers: json)
        stub_request(:patch, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return do
          merged_by_hand
          { status: 200, body: { state: "closed", merged: true }.to_json, headers: json }
        end
      end ].each do |by_hand|
        ChangeRequest.where(id: change.id).update_all(state: "waiting_for_approval", merge_sha: nil, merged_at: nil, approved_plan_hash: nil, approved_head_sha: nil, approved_at: nil)
        RootHold.delete_all
        by_hand.call
        expect(reject!).to have_attributes(state: "failed", merge_sha:, failure: "Pull request #42 was merged on GitHub, so it can't be rejected. Try again to finish it", detach_rejectable?: false)
        expect([ held?, change.reject!(actor: operator) ]).to eq([ true, false ])
      end
      expect(try_again!.state).to eq("waiting_for_approval") # no approval stands
      expect(guest.calls).to be_empty
    end
  end

  describe "Reject" do
    before do
      stub_request(:get, %r{/issues/42/comments}).to_return(status: 200, body: "[]", headers: json)
      stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/issues/42/comments").to_return(status: 201, body: "{}", headers: json)
    end

    let!(:closing) do
      stub_request(:patch, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return do
        pull(state: "closed")
        { status: 200, body: { state: "closed", merged: false }.to_json, headers: json }
      end
    end

    it "closes the pull request, then ends the change; a volume it left unmounted is mounted by a volumes run" do
      died(detach_step: "unmounted", detach_facts: { "vm" => "vm-1", "unit" => 2, "unmounted" => true })
      change.reject!(actor: operator)
      expect(page.status).to eq([ "run", "Rejecting" ])
      expect(change.plan_again!(actor: operator)).to be(false)
      expect(Run.where(job_type: "volumes")).to be_empty
      Runs::PullCloseJob.perform_now(Run.where(job_type: "pull_close").last.id)
      expect(change.reload).to have_attributes(state: "rejected", ended_by_label: operator.email, detach_step: nil)
      expect(closing).to have_been_requested.once
      run = Run.where(job_type: "volumes").sole
      expect(page.rejected_words).to eq("logs is still attached to db-1. It is being mounted again.")
      run.update_columns(state: "failed", failure_reason: "exit_status", finished_at: Time.current)
      expect([ page.rejected_words, page.detach.unmounted_run ]).to eq([ "logs is still attached to db-1, but not mounted.", run ])
      again = Runs.mount_volumes!(tenant: "legacy/fleet", name: "db-1", actor: operator)
      again.update_columns(state: "succeeded", finished_at: Time.current)
      expect([ page.rejected_words, page.detach.unmounted_run ]).to eq([ "logs is still attached to db-1.", nil ])
    end

    it "takes one that waits for approval, or whose apply waits for tests, and starts nothing when nothing was touched" do
      change.apply_run.update_columns(state: "running", parked_until: 1.minute.from_now, started_at: Time.current, heartbeat_at: Time.current)
      expect(reject!).to have_attributes(state: "rejected", approved_plan_hash: nil)
      expect([ page.rejected_words, Run.where(job_type: "volumes").count ]).to eq([ "Nothing was done.", 0 ])
    end

    it "does nothing when the pull request couldn't be closed" do
      stub_request(:patch, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 500, body: "{}", headers: json)
      died(detach_step: "unmounted", detach_facts: { "vm" => "vm-1", "unit" => 2, "unmounted" => true })
      expect(reject!).to have_attributes(state: "failed", unmounted?: true, detach_rejectable?: true)
      stub_request(:patch, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: { state: "closed", merged: false }.to_json, headers: json) # and yet open
      expect(reject!.state).to eq("failed")
      expect(Run.where(job_type: "volumes")).to be_empty
    end
  end

  describe "after the merge" do
    # It can only be finished: held, never rejected, with Try again.
    def stopped(headline, now, why)
      expect(change).to have_attributes(state: "failed", merge_sha:, plan_again?: true, detach_rejectable?: false)
      expect(says).to eq([ headline, now, why ])
      expect([ held?, change.reject!(actor: operator), off? ]).to eq([ true, false, false ])
      expect(page.detach.beside).to eq("Other changes in fleet (Legacy) wait until this is done.")
    end

    let(:safe) { "logs is unmounted, but still on db-1. Everything on it is safe." }

    it "goes on from every step the worker died at, under the approval it has" do
      %w[merging unmounted detaching].each do |step|
        host.vm!("db-1", system, data_disk, logs_disk)
        plan_json(detach_plan)
        RootHold.delete_all
        change.update_columns(state: "applying", approved_plan_hash: change.plan_hash)
        merged!(step)
        expect(says[1]).to eq(step == "detaching" ? "logs may still be on db-1." : safe)
        expect(try_again!).to have_attributes(state: "applied", detach_step: "detached"), step
        expect([ off?, held? ]).to eq([ true, false ])
      end
    end

    it "is done when the disk is off already, or the VM is gone" do
      { "detaching" => -> { host.vm!("db-1", system, data_disk) }, "detached" => -> { host.vms = {} } }.each do |step, gone|
        RootHold.delete_all
        change.update_columns(state: "applying", approved_plan_hash: change.plan_hash)
        merged!(step)
        gone.call
        plan_json(nothing)
        expect(try_again!).to have_attributes(state: "applied", failure: nil)
        expect(host.calls).not_to include(:take_off)
        expect(held?).to be(false)
      end
      expect(guest.calls).to be_empty
    end

    it "stops when something holds the volume again, which stays unmounted", :records_steps do
      guest.says = [ nil, "/srv/logs was unmounted, but it is still mounted for the container app-web" ]
      apply!
      stopped("Couldn't unmount logs", safe, "The container app-web still uses it.")
      expect(guest.calls.map(&:first)).to eq(%i[unmount unmount])
      guest.says = nil
      expect(try_again!.state).to eq("applied")
    end

    it "needs no proof of an instance that is off, and asks for one that runs but can't be reached to be fixed or turned off", :records_steps do
      merged!("unmounted")
      guest.reach = false
      try_again!
      stopped("Couldn't unmount logs", safe, "Fix or turn off db-1, then try again")
      host.vm!("db-1", system, data_disk, logs_disk, power: "poweredOff")
      expect(try_again!.state).to eq("applied")
      expect(steps_of(change)).to eq([ "final_checks done", "unmount_volume done was_off", "detach_volume done" ])
    end

    it "mounts the volume again when vSphere denies the permission, and unmounts it again when tried again", :records_steps do
      host.errors[:take_off] = [ VsphereDisks::TaskDenied.new("the host's task failed: Permission to perform this operation was denied.") ]
      apply!
      stopped("Couldn't detach logs", "logs is still attached to db-1.", "The console's ESXi user needs the permission to remove disks: add it, then try again")
      expect([ guest.mounted, change.unmounted? ]).to eq([ true, false ])
      expect(ChangeRequest.detaching_on("legacy/fleet", "db-1")).to eq(change) # no other run starts on it
      expect(try_again!.state).to eq("applied")
      expect(guest.calls).to eq([ [ :unmount, "--prove" ], [ :unmount, "--prove", "--again" ], [ :mount, { "name" => "logs", "unit" => 2 } ], [ :unmount, "--prove" ] ])
    end

    it "asks for the permission before it unmounts anything again" do
      merged!(nil, unmounted: false)
      Integration.for("vsphere").update_columns(last_check_state: "passed", last_checked_at: Time.current, check_results: [ { "ok" => true, "text" => "x", "remove_disk" => { "held" => "yes", "way" => "instance" } } ])
      allow_any_instance_of(Integrations::Checks::Vsphere).to receive(:remove_disk?).and_return(false) # rubocop:disable RSpec/AnyInstance
      expect(try_again!.failure).to include("needs the permission to remove disks")
      expect(guest.calls).to be_empty
    end

    it "says vSphere's reason when it refuses for another one", :records_steps do
      host.errors[:take_off] = [ VsphereDisks::Fault.new("the host answered HTTP 500: Another task is already in progress.") ]
      apply!
      stopped("Couldn't detach logs", safe, "vSphere said: Another task is already in progress")
      expect(try_again!.state).to eq("applied")
    end

    it "reads the host again when the answer is lost: off, still on, or not known" do
      host.errors[:take_off] = [ :after, Integrations::Http::Unreachable.new("esxi.lan didn't answer") ]
      expect(apply!.state).to eq("applied")
      host.vm!("db-1", system, data_disk, logs_disk)
      plan_json(detach_plan)
      change.update_columns(state: "applying", approved_plan_hash: change.plan_hash)
      merged!("unmounted")
      host.errors[:take_off] = [ Integrations::Http::Unreachable.new("esxi.lan didn't answer") ]
      try_again!
      stopped("Detach volume logs from db-1 didn't finish", safe, "vSphere said: esxi.lan didn't answer")
      host.errors = { take_off: [ VsphereGuestinfo::Error.new("the host named no task for the request") ], having: [ nil, Integrations::Http::Unreachable.new("esxi.lan didn't answer") ] }
      try_again!
      stopped("Detach volume logs from db-1 didn't finish", "logs may still be on db-1.", "vSphere said: esxi.lan didn't answer")
      expect(try_again!.state).to eq("applied")
    end

    # Its own file is a new one then, and the volume's only its parent: neither off, nor to be taken off.
    it "neither ends nor sends its request while db-1 has a snapshot" do
      merged!("unmounted")
      host.vm!("db-1", system, data_disk, FakeDisks.disk(2, "[datastore1] volumes/db-1/logs-000001.vmdk", file), snapshots: true, snapshot_files: [ file ])
      expect(try_again!.failure).to eq("Remove db-1's snapshot in ESXi, then try again")
      host.vm!("db-1", system, data_disk, FakeDisks.disk(2, "[datastore1] volumes/db-1/logs-000001.vmdk", file))
      expect(try_again!.failure).to include("is under another file on db-1, as after a snapshot")
      expect(host.calls).not_to include(:take_off)
      expect(held?).to be(true)
    end

    it "names another VM that has the disk, now or only in a snapshot, and ends once none has it" do
      merged!("unmounted")
      host.vm!("db-1", system, data_disk)
      [ -> { host.vm!("web-9", system, logs_disk, id: "vm-9") }, -> { host.vm!("web-9", system, id: "vm-9", snapshots: true, snapshot_files: [ file ]) } ].each do |has|
        has.call
        expect(try_again!.failure).to eq("web-9 has logs now. Take it off there in ESXi, then try again")
      end
      host.vms.delete("web-9")
      host.unread = [ "web-8" ]
      expect(try_again!.failure).to eq("vSphere can't say which disks web-8 has. Look at that in ESXi, then try again")
      host.unread = []
      plan_json(nothing)
      expect(try_again!.state).to eq("applied")
    end

    # What `proven` stands for, from the real sequence rather than written by hand.
    describe "with the instance off by then" do
      def turned_off = host.vm!("db-1", system, data_disk, logs_disk, power: "poweredOff")

      let(:start) { "Start db-1 first, then try again. If it can't start, take logs off it in ESXi, then try again" }

      it "goes on from an unmount this change proved" do
        host.errors[:having] = [ nil, VsphereGuestinfo::Error.new("the host answered HTTP 503: busy") ] # the final checks', then after the merge
        expect(apply!).to have_attributes(state: "failed", merge_sha:, unmounted?: true)
        expect(change.detach_fact("proven")).to be(true)
        turned_off
        expect(try_again!.state).to eq("applied")
        expect([ off?, guest.calls ]).to eq([ true, [ [ :unmount, "--prove" ] ] ])
      end

      it "looks at main last then too: one that has the volume on db-1 again keeps it there" do
        host.errors[:having] = [ nil, VsphereGuestinfo::Error.new("the host answered HTTP 503: busy") ]
        expect(apply!.detach_fact("proven")).to be(true)
        turned_off
        kept_on_main!(attached: [ data, logs ], at: "latest")
        expect(try_again!.failure).to eq("Main still has logs on db-1. Put main right, then try again")
        expect([ off?, host.calls.include?(:take_off), held? ]).to eq([ false, false, true ])
        kept_on_main!(at: "latest")
        expect(try_again!.state).to eq("applied")
      end

      it "doesn't once the volume was to be mounted again, whether that failed or the worker died in it" do
        [ -> { guest.mounts = false }, -> { allow(guest).to receive(:mount) { raise Runs::Ended } } ].each do |mount|
          RootHold.delete_all
          host.vm!("db-1", system, data_disk, logs_disk)
          change.update_columns(state: "applying", approved_plan_hash: change.plan_hash)
          merged!("unmounted")
          mount.call
          host.errors[:take_off] = [ VsphereDisks::TaskDenied.new("Permission to perform this operation was denied.") ]
          expect(try_again!.unmounted?).to be(true)
          expect(change.detach_fact("proven")).to be_nil
          died if change.reload.apply_run.running?
          turned_off
          expect(try_again!.failure).to eq(start)
          expect(off?).to be(false)
        end
      end

      it "doesn't once a later proof found something that holds the volume" do
        guest.says = [ nil, "/srv/logs was unmounted, but it is still mounted for the container app-web" ]
        apply!
        turned_off
        expect(try_again!.failure).to eq(start)
      end

      it "doesn't for one that is suspended" do
        merged!("unmounted")
        host.vm!("db-1", system, data_disk, logs_disk, power: "suspended")
        expect(try_again!.failure).to eq(start)
        expect(guest.calls).to be_empty
      end
    end

    it "looks at main as it is right before the disk goes, whatever was approved: it must have the volume off db-1, and keep it" do
      merged!("unmounted")
      guest.before_unmount = -> { kept_on_main!(attached: [ data, logs ], at: "latest") } # main changes meanwhile
      expect(try_again!.failure).to eq("Main still has logs on db-1. Put main right, then try again")
      expect([ host.calls.include?(:take_off), guest.calls.size, says[1] ]).to eq([ false, 1, safe ])
      expect(try_again!.failure).to include("Main still has logs on db-1")
      expect(guest.calls.size).to eq(1) # nor is anything unmounted for it
      guest.before_unmount = nil
      kept_on_main!(at: "latest")
      expect(try_again!.state).to eq("applied")
    end

    it "has Terraform read the merged commit again after that, never main as it is by then" do
      expect(apply!.state).to eq("applied")
      done = calls.filter_map { |call| call["tool"] == "git" && call["args"].first == "checkout" ? call["args"].last : ("plan" if call["tool"] == "terraform" && call["args"].first == "plan") }
      expect(done.last(3)).to eq([ "FETCH_HEAD", merge_sha, "plan" ])
    end

    it "is over once the disk is off, though the datastore can't be read" do
      host.errors[:file?] = Integrations::Http::Unreachable.new("esxi.lan didn't answer")
      expect(apply!).to have_attributes(state: "applied", failure: nil)
      expect([ held?, page.notice ]).to eq([ false, nil ])
      expect(lines(change.apply_run)).to include("Couldn't look for #{path} on the datastore: vSphere said: esxi.lan didn't answer.")
    end

    it "says that it is off when only what follows is left" do
      merged!("detached")
      expect(says[1]).to eq("logs is off db-1.")
    end

    it "never takes a disk off a VM that was off when it was read and is on by then" do
      merged!("unmounted")
      host.vm!("db-1", system, data_disk, logs_disk, power: "poweredOff")
      allow(host).to receive(:take_off).and_wrap_original do |take, *args, **more|
        host.vm!("db-1", system, data_disk, logs_disk)
        take.call(*args, **more)
      end
      expect(try_again!.failure).to eq("db-1 was off and isn't any more: try again")
      expect(off?).to be(false)
      allow(host).to receive(:take_off).and_call_original
      expect(try_again!.state).to eq("applied")
      expect(guest.calls).to eq([ [ :unmount, "--prove", "--again" ] ])
    end

    it "needs db-1 on again once the volume was mounted again" do
      host.errors[:take_off] = [ VsphereDisks::TaskDenied.new("Permission to perform this operation was denied.") ]
      apply!
      host.vm!("db-1", system, data_disk, logs_disk, power: "poweredOff")
      expect(try_again!.failure).to eq("Start db-1 first, then try again. If it can't start, take logs off it in ESXi, then try again")
      expect(off?).to be(false)
    end

    it "leaves the console's own instance to be finished in ESXi, and ends once it is" do
      merged!("unmounted")
      allow(MoveRequest).to receive(:console_named?).and_return(true)
      expect(try_again!.failure).to eq("db-1 runs the console: take logs off it in ESXi, then try again")
      host.vm!("db-1", system, data_disk)
      expect(try_again!.state).to eq("applied")
    end

    it "doesn't call it a failed unmount when another VM has the disk", :records_steps do
      merge_and = -> { host.vm!("web-9", system, logs_disk, id: "vm-9") }
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return { merge_and.call && { status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: json } }
      apply!
      expect(says).to eq([ "Couldn't detach logs", safe, "web-9 has logs now. Take it off there in ESXi, then try again" ])
      expect(steps_of(change).last).to start_with("detach_volume")
    end

    it "doesn't end while a VM still has the file after it was taken off, or can't be read" do
      merged!("unmounted")
      real = host.method(:having)
      reads = 0
      allow(host).to receive(:having) { |file| (reads += 1) == 2 ? VsphereDisks::Having.new(names: [ "db-1" ], unread: []) : real.call(file) }
      expect(try_again!).to have_attributes(state: "failed", failure: "db-1 still has logs: try again")
      expect(held?).to be(true)
      host.unread = [ "web-8", "web-9" ]
      expect(try_again!).to have_attributes(state: "failed", failure: "vSphere can't say which disks web-8 and web-9 have. Look at that in ESXi, then try again")
      host.unread = []
      expect(try_again!.state).to eq("applied")
    end

    it "asks again for a disk at another unit, and forgets the unmount" do
      { "vm-2" => "db-1 was made again outside the console. logs is at SCSI unit 4 there.", "vm-1" => "logs is at SCSI unit 4 on db-1 now, moved outside the console." }.each do |vm, why|
        RootHold.delete_all
        change.update_columns(state: "applying", approved_plan_hash: change.plan_hash, approved_head_sha: approved_sha, detach_facts: { "vm" => "vm-1", "unit" => 2 })
        merged!("unmounted")
        host.vm!("db-1", system, data_disk, FakeDisks.disk(4, file), id: vm)
        was = change.plan_hash
        expect(try_again!).to have_attributes(state: "waiting_for_approval", failure: why, unmounted?: false, detach_facts: { "vm" => vm, "unit" => 4 })
        expect(change.approve!(actor: operator, plan_hash: was)).to be(false) # the unit is part of what is approved
        expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be_truthy
        expect(apply!.state).to eq("applied")
        expect(guest.calls.last).to eq([ :unmount, "--prove" ])
      end
    end

    it "waits for approval for the VM that has the instance's name now" do
      merged!("unmounted")
      was = change.plan_hash
      host.vm!("db-1", system, data_disk, logs_disk, id: "vm-2")
      expect(try_again!).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil, merge_sha:)
      expect(change.plan_hash).not_to eq(was)
      expect(page.notice.now).to eq("db-1 was made again outside the console. logs is at SCSI unit 2 there.")
      expect([ held?, change.reject!(actor: operator), change.approve!(actor: operator, plan_hash: was) ]).to eq([ true, false, false ])
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be_truthy
      expect(apply!.state).to eq("applied")
      expect(off?).to be(true)
    end

    it "stops when its run was ended after the disk came off, and ends when it is tried again" do
      ended = false
      allow_any_instance_of(Runs::ApplyJob).to receive(:terraform_apply) do # rubocop:disable RSpec/AnyInstance
        next if ended

        ended = true
        change.apply_run.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current)
        raise Runs::Ended
      end
      expect(apply!).to have_attributes(state: "failed", detach_step: "detached", plan_again?: true)
      expect(lines(change.apply_run)).not_to include(match(/last plan couldn't be made/))
      expect(try_again!.state).to eq("applied")
      expect(host.calls.count(:take_off)).to eq(1)
    end

    it "ends when the file is gone, and says so" do
      merged!("detaching")
      host.vm!("db-1", system, data_disk)
      host.gone = true
      expect(try_again!.state).to eq("applied")
      expect([ page.notice.now, page.status ]).to eq([ "logs is off db-1, but its file is gone. Delete it on Disks.", [ "ok", "Done" ] ])
    end

    it "ends when something else of the VM was changed in ESXi" do
      merged!("detaching")
      host.vm!("db-1", system.with(kb: 99), data_disk)
      expect(try_again!.state).to eq("applied")
      expect(tool_calls("terraform", "apply")).to be_empty # its plan still changes something: drift, which Instances shows
    end

    it "keeps every other change of the tenant waiting, and says for what" do
      merged!("unmounted")
      resize = lambda do
        ChangeRequest.propose!(root: "legacy/fleet", title: "Resize", kind: "resize", files: [ { "write" => values.merge("name" => "web-1") } ], actor: operator)
      end
      expect { resize.call }.to raise_error(ChangeRequest::Held, "Finish detaching logs from db-1 first (change ##{change.id}).")
      expect(try_again!.state).to eq("applied")
      expect(resize.call).to be_proposing
    end
  end

  describe "other runs on the instance" do
    def run!(type, parameters = { "tenant" => "legacy/fleet", "instance" => "db-1" })
      Run.create!(job_type: type, parameters:, root: "legacy/fleet", state: "running", started_at: Time.current, heartbeat_at: Time.current, **Run.starter_columns(operator))
    end

    it "is refused to those that mount volumes or start containers, from the unmount until it is over, never to backups" do
      change.update_columns(detach_step: "unmounted")
      %w[volumes services_restart postgres_upgrade].each { |type| expect { Runs::DetachBlock.refuse!(run!(type)) }.to raise_error(Runs::Failure, "Finish detaching logs from db-1 first (change ##{change.id}): nothing was done") }
      install = run!("service_install", { "tenant" => "legacy/fleet", "change_request" => change.id })
      expect { Runs::DetachBlock.refuse!(install) }.to raise_error(Runs::Failure)
      %w[backup_now restore size_check].each { |type| expect(Runs::DetachBlock.refuse!(run!(type))).to be_nil }
      expect(Runs::DetachBlock.refuse!(run!("volumes", { "tenant" => "legacy/fleet", "instance" => "web-1" }))).to be_nil
      change.mounted_again!
      expect(Runs::DetachBlock.refuse!(run!("volumes"))).to be_nil
      change.update_columns(merge_sha:, state: "failed")
      expect { Runs::DetachBlock.refuse!(run!("volumes")) }.to raise_error(Runs::Failure)
      change.update_columns(state: "applied")
      expect(Runs::DetachBlock.refuse!(run!("volumes"))).to be_nil
    end

    it "waits for one that started just before the unmount" do
      expect(Runs::DetachBlock.claim!(change).tap { change.mounted_again! }).to be(true)
      run!("volumes")
      expect(Runs::DetachBlock.claim!(change)).to be(false)
      expect(change.reload.detach_step).to be_nil
    end
  end

  describe "the propose run" do
    let(:instance_file) { Generated::InstanceFile.new(tenant: "legacy/fleet", **values.merge("volumes" => [ data, logs ]).symbolize_keys) }

    before do
      stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: json)
      FileUtils.mkdir_p(fake.join("files", instance_file.path).dirname)
      fake.join("files", instance_file.path).write(instance_file.content)
      FileUtils.rm_f(Dir[fake.join("files/tf-config/projects/fleet/volumes_*")]) # nothing detached yet
    end

    def propose
      change = ChangeRequest.propose!(root: "legacy/fleet", title: "Detach", files: [ files.first, { "volumes" => { "name" => "db-1", "volumes" => [ logs.except("unit") ] } } ], actor: operator, kind: "volume_detach", volume_path: path)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
      change.reload
    end

    it "keeps the volume in the instance's volumes file, from main's, and records the VM and the unit it is approved for" do
      kept = Generated::VolumesFile.new(tenant: "legacy/fleet", name: "db-1", volumes: [ { "name" => "old", "size_gb" => 5, "path" => "volumes/db-1/old.vmdk" } ])
      fake.join("files", kept.path).write(kept.content)
      made = propose
      expect(made).to have_attributes(state: "waiting_for_approval", failure: nil, detach_facts: { "vm" => "vm-1", "unit" => 2 }, detach_step: nil)
      expect(made.files.last.dig("volumes", "volumes").map { _1["name"] }).to eq(%w[logs old])
      expect(made.plan_facts).to include("complete" => true, "also" => [], "rows" => [ include("label" => "Volume logs, 10 GB", "was" => "On db-1", "value" => "Unattached") ])
      expect(made.plan_facts["effects"].map { _1["text"] }).to eq([ "db-1 can't use /srv/logs any more", "Everything on the volume is kept", "db-1 keeps running" ])
    end

    it "refuses a volume main no longer has on the instance, with nothing pushed" do
      fake.join("files", instance_file.path).write(Generated::InstanceFile.new(tenant: "legacy/fleet", **values.merge("volumes" => [ data ]).symbolize_keys).content)
      expect(propose.failure).to end_with("on main doesn't have #{path}: nothing was pushed")
      expect(tool_calls("git", "push")).to be_empty
    end

    it "refuses any plan but that one disk's, and can be tried again once the rest is finished" do
      plan_json(detach_plan(extra: [ other ]))
      made = propose
      expect(made).to have_attributes(state: "failed", replan_head_sha: approved_sha, plan_again?: true, detach_rejectable?: true)
      expect(ChangePage.new(made).notice.now).to eq("Nothing was done.")
    end
  end

  describe "the plan check" do
    def refusal(**) = Runs::TerraformPlan.new(detach_plan(**)).detach_refusal("db-1", path)

    let(:three) { [ disk("", 0, 0), disk("logs", 2, 1), disk("data", 1, 2) ] }

    it "takes one disk less, the others as they are but for what their place gives them" do
      expect(refusal).to be_nil # the last volume, and the only other
      expect(refusal(before: three, after: [ disk("", 0, 0), disk("data", 1, 1) ])).to be_nil # created from an image: the one behind it takes its place
      expect(refusal(before: three, after: [ disk("", 0, 0), disk("data", 1, 2) ])).to be_nil # imported or moved: matched by its label, it keeps its own
      expect(refusal(before: [ disk("", 0, 0), disk("logs", 2, 1) ], after: [ disk("", 0, 0) ])).to be_nil
    end

    it "refuses anything else" do
      { { after: [ disk("", 0, 0), disk("data", 1, 1), disk("logs", 2, 2) ] } => "leave db-1 with other disks than it has now",
        { after: [ disk("", 0, 0) ] } => "leave db-1 with other disks than it has now",
        { after: [ disk("", 0, 0).merge("size" => 70), disk("data", 1, 1) ] } => "also change db-1's disk disk0 (size)",
        { after: [ disk("", 0, 0), disk("data", 1, 1).merge("unit_number" => 3) ] } => "also change db-1's disk volume-data (unit_number)",
        { after: [ disk("", 0, 0), disk("data", 1, 1).merge("label" => "x") ] } => "also change db-1's disk volume-data (label)",
        { after: [ disk("", 0, 0), disk("data", 1, 1).merge("path" => "volumes/db-1/other.vmdk") ] } => "leave db-1 with other disks than it has now",
        { vm: { "memory" => 8192 } } => "also change db-1's memory",
        { extra: [ other ] } => "also update module.lb.cloudflare_record.this[0]" }.each { |changed, why| expect(refusal(**changed)).to eq("The plan would #{why}"), why }
      expect(refusal(before: three + [ disk("logs", 3, 3) ])).to eq("db-1 has 2 disks with #{path}, not one")
      expect(Runs::TerraformPlan.new(nothing).detach_refusal("db-1", path)).to eq("The plan wouldn't take #{path} off db-1")
      replace = detach_plan
      replace["resource_changes"].first["change"]["actions"] = %w[delete create]
      expect(Runs::TerraformPlan.new(replace).detach_refusal("db-1", path)).to eq("The plan would delete and create db-1")
      expect(Runs::TerraformPlan.new(detach_plan.merge("errored" => true)).detach_refusal("db-1", path)).to eq("The plan isn't whole")
      unknown = detach_plan
      unknown["resource_changes"].first["change"]["after_unknown"] = { "disk" => [ { "uuid" => true }, { "path" => true } ] }
      expect(Runs::TerraformPlan.new(unknown).detach_refusal("db-1", path)).to eq("The plan would also change db-1's disk volume-data (path)")
    end
  end
end

require "rails_helper"

# A volume's Grow and Delete through the propose and apply runs (VOLUME-DISKS part 3, ADR 0017; owner, 2026-12-20),
# against stand-ins for git and terraform and a stand-in for vSphere's API. No host is reached.
RSpec.describe "Volume Grow and Delete runs" do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let(:path) { "volumes/db-1/data.vmdk" }
  let(:values) do
    { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 60, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "disk_uuid" => true }
  end
  let(:data) { { "name" => "data", "size_gb" => 100, "unit" => 1, "path" => path } }
  let(:esxi) { FakeEsxi.new }
  let!(:checks) { stub_ci(ci_passed) }
  let!(:merge) do
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
  end

  before do
    answer("head", merge_sha)
    allow(VsphereGuestinfo).to receive(:new).and_return(esxi)
    allow_any_instance_of(Runs::ApplyJob).to receive(:sleep) # rubocop:disable RSpec/AnyInstance
  end

  # A plan of db-1's root: the volume's file, its change, and db-1's VM with it attached at real_gb.
  def plan(actions, before: 100, after: 200, real: 100, power: "poweredOn", extra: [], attached: true, file_path: path)
    vm_disks = [ { "label" => "disk0", "size" => 60, "unit_number" => 0, "attach" => false } ]
    vm_disks << { "label" => "volume-data", "size" => real, "unit_number" => 1, "attach" => true, "path" => file_path } if attached
    disk_values = { "vmdk_path" => file_path, "size" => before, "type" => "thin" }
    change = { "address" => "vsphere_virtual_disk.#{file_path.split('/')[1]}_data", "mode" => "managed", "type" => "vsphere_virtual_disk",
               "change" => { "actions" => actions, "before" => disk_values, "after" => actions == %w[delete] ? nil : disk_values.merge("size" => after), "after_unknown" => {} } }
    vm = { "address" => "module.db-1.vsphere_virtual_machine.this", "mode" => "managed", "type" => "vsphere_virtual_machine",
           "values" => { "name" => "db-1", "power_state" => power == "poweredOn" ? "on" : "off", "num_cpus" => 2, "memory" => 4096, "disk" => vm_disks } }
    { "format_version" => "1.2", "configuration" => { "root_module" => { "module_calls" => { "db-1" => { "source" => "../../modules/vm" } } } },
      "prior_state" => { "values" => { "root_module" => { "resources" => [ { "address" => change["address"], "mode" => "managed", "type" => "vsphere_virtual_disk", "values" => disk_values } ],
                                                         "child_modules" => [ { "address" => "module.db-1", "resources" => [ vm ] } ] } } },
      "planned_values" => { "root_module" => { "resources" => actions == %w[delete] ? [] : [ { "address" => change["address"], "mode" => "managed", "type" => "vsphere_virtual_disk", "values" => disk_values.merge("size" => after) } ],
                                               "child_modules" => [ { "address" => "module.db-1", "resources" => [ vm ] } ] } },
      "resource_changes" => [ change, *extra ] }
  end

  # db-1's VM losing the volume's disk; changed: anything else that changes with it.
  def detach(changed = {}, disks: [ { "label" => "disk0", "size" => 60 } ])
    before = { "num_cpus" => 2, "memory" => 4096, "disk" => [ { "label" => "disk0", "size" => 60 }, { "label" => "volume-data", "attach" => true, "path" => path, "unit_number" => 1 } ] }
    { "address" => "module.db-1.vsphere_virtual_machine.this", "module_address" => "module.db-1", "mode" => "managed", "type" => "vsphere_virtual_machine",
      "change" => { "actions" => %w[update], "before" => before, "after" => before.except("disk").merge(changed, "disk" => disks), "after_unknown" => { "disk" => [ {} ] } } }
  end

  def approved(kind, files, json, volume: path)
    plan_json(json)
    fingerprint = Runs::TerraformPlan.new(json).fingerprint
    change = ChangeRequest.create!(root: "legacy/fleet", title: "#{kind} data", state: "waiting_for_approval", plan_hash: fingerprint, head_sha: "b" * 40, base_sha: main_sha,
                                   pr_number: 42, branch: "console/change-1", kind:, volume_path: volume, files:, needs_power_off: Runs::TerraformPlan.new(json).power_off?,
                                   **ChangeRequest.requested_by(operator))
    expect(change.approve!(actor: operator, plan_hash: fingerprint, power_off: true)).to be_truthy
    change
  end

  def vm_access! = Integration.transaction { Integration.for("vm_access").change!(settings: { user: "opsuser" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }

  def apply!(change)
    Runs::ApplyJob.perform_now(change.apply_run.id)
    change.reload
  end

  def again!(change)
    change.update_columns(state: "applying", failure: nil, merge_sha: nil)
    change.apply_run.update_columns(state: "queued")
    apply!(change)
  end

  def grow_attached(json = plan(%w[update]))
    approved("volume_grow", [ { "write" => values.merge("volumes" => [ data.merge("size_gb" => 200) ]) } ], json)
  end

  describe "an attached volume's Grow" do
    it "shuts the guest down, applies, powers it on, waits for its boot and confirms the size, then grows the filesystem in a run of its own" do
      change = grow_attached
      expect(change.needs_power_off).to be(true) # the plan shows it; approval confirmed it
      allow(esxi).to receive(:tools_running?).and_return(false, true)
      expect(apply!(change)).to have_attributes(state: "applied", volume_powered_off_at: nil)
      expect(esxi.called).to eq(%i[attached_disk_gb power_state shutdown_guest power_state power_on power_state attached_disk_gb])
      expect(esxi).to have_received(:tools_running?).twice
      expect(tool_calls("terraform", "apply").size).to eq(1)
      expect(lines(change.apply_run)).to include("vSphere has #{path} at 100 GB.", "Shutting db-1's guest down for the grow.", "db-1 is powered off.", "Powered db-1 on.",
                                                 "db-1 has booted.", "vSphere has #{path} at 200 GB now.", "Mounting db-1's volumes with Ansible, in a run of its own.")
      expect(Run.find_by!(job_type: "volumes").parameters).to eq("tenant" => "legacy/fleet", "instance" => "db-1")
    end

    it "grows an instance that is off already and leaves it off" do
      change = grow_attached(plan(%w[update], power: "poweredOff"))
      esxi.state = "poweredOff"
      expect(apply!(change)).to have_attributes(state: "applied", volume_powered_off_at: nil)
      expect(esxi.called).not_to include(:shutdown_guest, :power_on)
      expect(lines(change.apply_run)).to include("db-1 was off before the grow and stays off.",
                                                 "db-1 is off, so no volumes run was started: the first plan that sees it running starts one, and its Disks tab offers Grow filesystem.")
      expect(Run.where(job_type: "volumes")).to be_empty
      expect(change.reload.filesystem_ungrown_at).to be_present # its filesystem waits for db-1 (owner, 2026-12-21)
    end

    it "powers the instance on even when the apply fails, and fails with the apply's reason" do
      change = grow_attached
      answer("apply_fails", "")
      expect(apply!(change)).to have_attributes(state: "failed", volume_powered_off_at: nil)
      expect(esxi.state).to eq("poweredOn")
      expect(change.failure).to include("terraform")
    end

    it "powers the instance on when the run is ended mid-apply, and the run stops quietly" do
      change = grow_attached
      allow_any_instance_of(Runs::ApplyJob).to receive(:apply_roots) do # rubocop:disable RSpec/AnyInstance
        change.apply_run.update_columns(state: "cancelled")
        raise Runs::Ended
      end
      apply!(change)
      expect(esxi.called.last(2)).to eq(%i[power_on power_state])
      expect(change).to have_attributes(volume_powered_off_at: nil)
      expect(esxi.state).to eq("poweredOn")
    end

    it "fails loudly, saying the instance is off, when it can't power it on, and the change's next run powers it on first" do
      change = grow_attached
      esxi.errors[:power_on] = VsphereGuestinfo::Error.new("the host's task failed: no")
      expect(apply!(change).failure).to eq("db-1 is powered off: the volume was grown, but powering it on failed (the host's task failed: no). Power it on in ESXi's host client now")
      expect(change.volume_powered_off_at).to be_present
      expect(again!(change).failure).to eq("db-1 may be powered off: an earlier run powered it off for this grow, and powering it on failed (the host's task failed: no). " \
                                           "Power it on in ESXi's host client, then try again")
      expect(tool_calls("terraform", "apply").size).to eq(1)
      esxi.errors = {}
      esxi.sizes = [ 200 ]
      expect(again!(change).failure).to include("vSphere has #{path} at 200 GB already")
      expect(lines(change.apply_run)).to include("An earlier run powered db-1 off for this grow and didn't power it on again.", "Powered db-1 on.")
      expect(change.reload.volume_powered_off_at).to be_nil

      answer("apply_fails", "")
      esxi.sizes = [ 100 ]
      esxi.errors[:power_on] = VsphereGuestinfo::Error.new("no")
      expect(again!(change).failure).to start_with("db-1 is powered off: the apply didn't finish (")
      esxi.errors = { power_state: [ nil, nil, VsphereGuestinfo::Error.new("gone") ] }
      esxi.state = "poweredOn"
      change.update_columns(volume_powered_off_at: nil)
      expect(again!(change).failure).to match(/\Adb-1 is powered off: the apply didn't finish \(.+\), and powering it on failed \(gone\)\. Power it on in ESXi's host client now\z/)
    end

    # The same as an instance that was off (review of #358): once the operator powers it on, the first plan that sees it
    # running grows the filesystem, and Disks offers Grow filesystem meanwhile. Not when the apply itself failed.
    it "marks the filesystem as not grown when the grow applied but the instance couldn't be powered on again" do
      change = grow_attached
      esxi.errors[:power_on] = VsphereGuestinfo::Error.new("no")
      expect(apply!(change)).to have_attributes(state: "failed", volume_powered_off_at: be_present, filesystem_ungrown_at: be_present, filesystem_auto_started_at: nil)
      expect(Run.where(job_type: "volumes")).to be_empty
      change.update_columns(filesystem_ungrown_at: nil, volume_powered_off_at: nil)
      answer("apply_fails", "")
      esxi.sizes = [ 100 ]
      expect(again!(change)).to have_attributes(state: "failed", filesystem_ungrown_at: nil)
    end

    it "powers it on, or says it is on already, from the next propose run, before anything is planned" do
      change = grow_attached
      allow_any_instance_of(Runs::ProposeJob).to receive(:recover_merge).and_raise(Runs::Failure.new("refused", "stop here")) # rubocop:disable RSpec/AnyInstance
      propose = lambda do
        change.update_columns(state: "proposing", failure: nil)
        run = Runs.start!(job_type: "propose", parameters: { root: "legacy/fleet", change_request: change.id }, actor: operator)
        Runs::ProposeJob.perform_now(run.id)
        change.reload
        run
      end
      change.update_columns(volume_powered_off_at: Time.current)
      esxi.state = "poweredOff"
      propose.()
      expect(change).to have_attributes(volume_powered_off_at: nil, failure: "stop here")
      expect(esxi.state).to eq("poweredOn")
      change.update_columns(volume_powered_off_at: Time.current)
      expect(lines(propose.())).to include("db-1 is poweredOn.")
      change.update_columns(volume_powered_off_at: Time.current)
      esxi.state = nil # no VM
      propose.()
      expect(change.failure).to start_with("db-1 may be powered off: an earlier run powered it off for this grow, and powering it on failed (no VM called db-1)")
      esxi.state = "poweredOff"
      allow(esxi).to receive(:power_on).and_return(true) # the task succeeded, yet it is still off
      propose.()
      expect(change.failure).to include("(it is poweredOff after the power-on)")
    end

    it "powers on unasked only while the worker's power-off is recent, and otherwise waits for the operator to confirm" do
      change = grow_attached
      change.update_columns(volume_powered_off_at: Time.utc(2026, 12, 18, 9, 30))
      esxi.state = "poweredOff"
      expect(apply!(change).failure).to eq("the worker powered db-1 off for this grow at 2026-12-18 09:30 UTC and didn't power it on again; that was too long ago to power it on " \
                                           "unasked. Power it on, or leave it off, in ESXi's host client, then confirm its power on this change's page")
      expect(esxi.called).to be_empty
      expect(change.power_checked!(actor: operator)).to be(true)
      expect(change.reload.volume_powered_off_at).to be_nil
      expect(AuditEvent.where(action: Audit::Actions::CHANGE_POWER_CHECKED).sole.changeset).to include("instance" => "db-1")
      expect(change.power_checked!(actor: operator)).to be(false)
    end

    it "says the instance may be off when anything else fails while it is off" do
      change = grow_attached
      esxi.errors[:power_on] = RuntimeError.new("boom")
      expect(apply!(change).failure).to eq("the worker hit an error (RuntimeError). db-1 may be powered off: the worker powered it off for this grow. Plan again powers it on " \
                                           "first, or power it on in ESXi's host client and confirm on this change's page.")
    end

    it "treats a Grow vSphere already has as applied, as after a power-on that failed, and grows the filesystem" do
      grown = plan(%w[update])
      grown["resource_changes"] = []
      change = grow_attached(grown)
      esxi.sizes = [ 200 ]
      expect(apply!(change).state).to eq("applied")
      expect(lines(change.apply_run)).to include("vSphere has #{path} at 200 GB already: an earlier run grew it.", "Mounting db-1's volumes with Ansible, in a run of its own.")
      expect(esxi.called).not_to include(:shutdown_guest)
      Run.where(job_type: "volumes").delete_all
      esxi.state = "poweredOff"
      expect(again!(change).state).to eq("applied")
      expect(lines(change.apply_run)).to include("db-1 is off, so no volumes run was started: the first plan that sees it running starts one, and its Disks tab offers Grow filesystem.")
      esxi.errors[:power_state] = VsphereGuestinfo::Error.new("busy")
      expect(again!(change).state).to eq("applied")
      expect(Run.where(job_type: "volumes")).to be_empty
    end

    it "says the instance may be off when the worker stops mid-grow and its run is recovered" do
      change = grow_attached
      change.update_columns(volume_powered_off_at: Time.current)
      change.apply_run.update_columns(state: "running", heartbeat_at: 1.hour.ago)
      Runs.recover_interrupted!
      expect(change.reload.failure).to end_with("db-1 may be powered off: the worker powered it off for this grow. Plan again powers it on first, or power it on in ESXi's host " \
                                                "client and confirm on this change's page.")
    end

    # Once the guest was asked to shut down, every way out powers it on again if it is off, or says it may be off and
    # keeps the record for the change's next run. There is no hard power-off.
    it "goes by the size it reads from vSphere, whatever the plan says of an attached volume's: none, or 0" do
      [ nil, 0 ].each do |real|
        ChangeRequest.update_all(state: "rejected")
        change = grow_attached(plan(%w[update], real:))
        esxi.sizes = [ 250 ]
        expect(apply!(change).failure).to eq("vSphere has #{path} at 250 GB already: grow it beyond 250 GB. Nothing was changed")
        expect(esxi.called).not_to include(:shutdown_guest)
      end
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "applies nothing when the guest won't shut down, and powers it on again or says it may be off" do
      stub_const("Runs::VolumeSequence::SHUTDOWN_WAIT", 0.seconds)
      change = grow_attached
      esxi.sizes = [ 100 ]
      esxi.shutdown_polls = Float::INFINITY
      expect(apply!(change).failure).to eq("db-1: it didn't shut down within 0 seconds. Nothing was applied, and db-1 may still power off, as its guest was asked to shut down. " \
                                           "Look at it in ESXi's host client; this change's next run powers it on if it is off")
      expect(change.volume_powered_off_at).to be_present
      expect(change).not_to be_untouched
      esxi.shutdown_polls = 2 # down just after the wait
      expect(again!(change).failure).to eq("db-1's guest went down, but it didn't shut down within 0 seconds: it was powered on again, and nothing was applied")
      expect([ esxi.state, change.volume_powered_off_at ]).to eq([ "poweredOn", nil ])
      esxi.shutdown_polls = 2
      esxi.errors[:power_on] = VsphereGuestinfo::Error.new("the host's task failed: no")
      expect(again!(change).failure).to eq("db-1 is powered off: nothing was applied, and powering it on failed (the host's task failed: no). Power it on in ESXi's host client now")
      esxi.errors = {}
      esxi.state = "poweredOn"
      change.update_columns(volume_powered_off_at: nil)
      esxi.errors[:shutdown_guest] = VsphereGuestinfo::Error.new("the host answered HTTP 500: tools not running")
      expect(again!(change).failure).to start_with("db-1: asking it to shut down failed (the host answered HTTP 500: tools not running). Nothing was applied, and db-1 may still")
      esxi.errors = { shutdown_guest: Integrations::Http::Unreachable.new("timed out"), power_state: [ nil, Integrations::Http::Unreachable.new("timed out") ] }
      change.update_columns(volume_powered_off_at: nil)
      expect(again!(change).failure).to eq("db-1: asking it to shut down failed (timed out), and its power state can't be read (timed out). Nothing was applied, and db-1 may be " \
                                           "powered off: power it on in ESXi's host client if it is; this change's next run does if it can")
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "applies nothing to an instance that is suspended, gone, unreadable, or runs the console" do
      change = grow_attached
      esxi.sizes = [ 100 ]
      esxi.state = "suspended"
      expect(apply!(change).failure).to eq("db-1 is suspended: power it on in ESXi first. Nothing was applied")
      esxi.state = nil
      expect(again!(change).failure).to eq("vSphere has no VM called db-1: nothing was applied")
      esxi.state = "poweredOn"
      esxi.errors[:power_state] = VsphereGuestinfo::Error.new("the host answered HTTP 503")
      expect(again!(change).failure).to eq("couldn't read db-1's power state (the host answered HTTP 503): nothing was applied")
      esxi.errors = {}
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      expect(again!(change).failure).to eq("db-1 runs the console: the grow would power it off mid-apply. Nothing was applied")
      expect(change).to be_untouched
      expect(esxi.called).not_to include(:shutdown_guest)
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    # Its own instance is checked when it is shut down (above); any other that its plan would power off, before it is applied.
    it "applies nothing when the grow's plan would also power off the console's own instance" do
      allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(console_vm: { tenant: "legacy/fleet", name: "console" }))
      other = { "address" => "module.console.vsphere_virtual_machine.this", "module_address" => "module.console", "mode" => "managed", "type" => "vsphere_virtual_machine",
                "change" => { "actions" => %w[update], "before" => { "name" => "console", "num_cpus" => 2, "memory" => 4096 }, "after" => { "name" => "console", "num_cpus" => 4, "memory" => 4096 } } }
      esxi.sizes = [ 100 ]
      expect(apply!(grow_attached(plan(%w[update], extra: [ other ]))).failure).to eq("the plan would power off console, which runs this console: nothing was applied")
      expect(esxi.called).not_to include(:shutdown_guest)
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "keeps the grow when the guest is slow to boot or its size can't be read after, saying so" do
      stub_const("Runs::VolumeSequence::BOOT_WAIT", 0.seconds)
      change = grow_attached
      esxi.boots = false
      expect(apply!(change).state).to eq("applied")
      expect(lines(change.apply_run)).to include("db-1 was powered on, but its guest tools didn't start within 0 seconds: look at its console in ESXi's host client. " \
                                                 "If the volumes step fails meanwhile, Retry it once db-1 is up.")
      esxi.errors = { tools_running?: Integrations::Http::Unreachable.new("timed out"), attached_disk_gb: [ nil, VsphereGuestinfo::Error.new("busy") ] }
      esxi.sizes = [ 100 ]
      again!(change)
      expect(change.state).to eq("applied")
      expect(lines(change.apply_run)).to include("db-1 was powered on, but whether it booted couldn't be read (timed out).",
                                                 "The apply finished, but #{path}'s size couldn't be read from vSphere afterwards (busy): Disks shows it after the next plan.")
    end

    it "refuses a size no more than vSphere's before anything is done, and fails when vSphere's size after isn't the one asked" do
      change = grow_attached
      esxi.sizes = [ 200 ]
      expect(apply!(change).failure).to eq("vSphere has #{path} at 200 GB already: grow it beyond 200 GB. Nothing was changed")
      expect(esxi.called).not_to include(:shutdown_guest)
      esxi.sizes = [ 100 ]
      expect(again!(change).failure).to eq("the apply finished, but vSphere has #{path} at 100 GB, not 200 GB: Terraform's state now records 200 GB, which the disk hasn't. " \
                                           "Grow it beyond 200 GB to set it right")
      esxi.sizes = [ nil ]
      expect(again!(change).failure).to eq("vSphere has no disk at #{path}: nothing was changed")
      esxi.errors[:attached_disk_gb] = VsphereGuestinfo::Error.new("the host answered HTTP 500")
      expect(again!(change).failure).to eq("couldn't read #{path}'s size from vSphere (the host answered HTTP 500): nothing was changed")
    end

    it "goes by what the plan says the volume is attached to" do
      change = approved("volume_grow", [ { "volumes" => { "name" => "db-1", "volumes" => [ data.except("unit").merge("size_gb" => 200) ] } } ], plan(%w[update], power: "poweredOff"))
      expect(apply!(change).failure).to eq("the plan has #{path} attached to db-1, which the change doesn't: nothing was changed")
      expect(esxi.called).to be_empty
    end
  end

  it "grows an unattached volume with no downtime, its size read from the datastore before and after" do
    unattached = "volumes/web-old/data.vmdk"
    files = [ { "volumes" => { "name" => "web-old", "volumes" => [ { "name" => "data", "size_gb" => 80, "path" => unattached } ] } } ]
    change = approved("volume_grow", files, plan(%w[update], before: 50, after: 80, attached: false, file_path: unattached), volume: unattached)
    esxi.sizes = [ 50, 80 ]
    expect(apply!(change).state).to eq("applied")
    expect(esxi.calls).to eq([ [ :file_disk_gb, unattached ], [ :file_disk_gb, unattached ] ])
    expect(Run.where(job_type: "volumes")).to be_empty
  end

  describe "the steps recorded (CHANGE-STEPS)", :records_steps do
    it "are the shutdown, the grow and the start, then the volumes run, each with its lines of the log" do
      change = grow_attached
      apply!(change)
      expect(steps_of(change)).to eq([ "final_checks done", "shut_down done", "grow_disk done", "start_instance done", "grow_filesystem follows" ])
      *own, follow = change.steps.to_a
      expect(follow.run).to eq(Run.find_by!(job_type: "volumes"))
      expect(own.map(&:run_id).uniq).to eq([ change.apply_run_id ])
      expect(own.each_cons(2).map { |a, b| b.first_line - a.last_line }.uniq).to eq([ 1 ])
      texts = change.apply_run.log_lines.where(position: own[1].first_line..own[1].last_line).pluck(:text)
      expect(texts).to include("Shutting db-1's guest down for the grow.", "db-1 is powered off.")
      expect(texts).not_to include("Powered db-1 on.")
    end

    it "name the volumes run that was on its way already, while it was still queued" do
      change = grow_attached
      busy = Runs.mount_volumes!(tenant: "legacy/fleet", name: "db-1", actor: operator)
      apply!(change)
      expect(change.steps.last).to have_attributes(name: "grow_filesystem", run: busy, note: nil)
    end

    # It may have read main before the merge, so what it comes to says nothing of this Grow (review of #396).
    it "don't name one that was running before the apply finished, and start no second" do
      change = grow_attached
      Runs.mount_volumes!(tenant: "legacy/fleet", name: "db-1", actor: operator).update!(state: "running", started_at: 1.minute.ago, heartbeat_at: Time.current)
      expect(apply!(change).state).to eq("applied")
      expect(change.steps.last).to have_attributes(name: "grow_filesystem", state: "follows", run: nil, note: "another_going")
      expect(Run.where(job_type: "volumes").count).to eq(1)
    end

    it "have a size vSphere refuses stop at the Final checks, with nothing shut down" do
      change = grow_attached
      esxi.sizes = [ 200 ]
      expect(apply!(change).state).to eq("failed")
      expect(steps_of(change)).to eq([ "final_checks running" ])
    end

    it "have a disk that didn't grow be the disk's failure, not the start's" do
      change = grow_attached
      esxi.sizes = [ 100 ]
      expect(apply!(change).failure).to start_with("the apply finished, but vSphere has #{path} at 100 GB, not 200 GB")
      expect(steps_of(change)).to eq([ "final_checks done", "shut_down done", "grow_disk failed", "start_instance done" ])
      grown, started = change.steps.last(2)
      expect(grown.last_line).to be < started.first_line
    end

    it "keep a follow-up that couldn't be started, with no run" do
      change = grow_attached
      allow(Runs).to receive(:mount_volumes!).and_raise(ActiveRecord::ConnectionTimeoutError)
      expect(apply!(change).state).to eq("applied")
      expect(change.steps.last).to have_attributes(name: "grow_filesystem", state: "follows", run: nil)
    end

    it "say the instance was off, and start nothing" do
      change = grow_attached(plan(%w[update], power: "poweredOff"))
      esxi.state = "poweredOff"
      apply!(change)
      expect(steps_of(change)).to eq([ "final_checks done", "shut_down done was_off", "grow_disk done" ])
    end

    it "are the failed grow and the start that still followed" do
      change = grow_attached
      answer("apply_fails", "")
      expect(apply!(change).state).to eq("failed")
      expect(steps_of(change)).to eq([ "final_checks done", "shut_down done", "grow_disk failed", "start_instance done" ])
    end

    it "leave the step a run stopped on running, and a new attempt has its own" do
      change = grow_attached
      esxi.errors[:power_on] = VsphereGuestinfo::Error.new("the host's task failed: no")
      apply!(change)
      expect(steps_of(change)).to eq([ "final_checks done", "shut_down done", "grow_disk done", "start_instance running" ])
      first = change.apply_run
      esxi.errors = {}
      esxi.sizes = [ 200 ]
      change.update_columns(state: "applying", failure: nil, merge_sha: nil)
      change.update_columns(apply_run_id: Runs.start!(job_type: "apply", parameters: { root: "legacy/fleet", change_request: change.id }, actor: operator).id)
      apply!(change)
      expect(steps_of(change, run: first).last).to eq("start_instance running")
      expect(steps_of(change).first).to start_with("final_checks")
    end

    it "say a disk was grown already" do
      change = grow_attached(plan(%w[no-op], before: 200, real: 200))
      esxi.sizes = [ 200 ]
      expect(apply!(change).state).to eq("applied")
      expect(steps_of(change)).to eq([ "final_checks done", "grow_disk done grown_already", "grow_filesystem follows" ])
    end

    it "are the one step of an unattached volume's grow or delete" do
      unattached = "volumes/web-old/data.vmdk"
      files = [ { "volumes" => { "name" => "web-old", "volumes" => [ { "name" => "data", "size_gb" => 80, "path" => unattached } ] } } ]
      change = approved("volume_grow", files, plan(%w[update], before: 50, after: 80, attached: false, file_path: unattached), volume: unattached)
      esxi.sizes = [ 50, 80 ]
      apply!(change)
      expect(steps_of(change)).to eq([ "final_checks done", "grow_disk done" ])
      change = approved("volume_delete", [ { "volumes" => { "name" => "web-old", "volumes" => [] } } ], plan(%w[delete], attached: false, file_path: unattached), volume: unattached)
      apply!(change)
      expect(steps_of(change)).to eq([ "final_checks done", "delete_disk done" ])
    end
  end

  describe "an attached volume's Delete" do
    let(:ansible) { instance_double(Runs::VolumeAnsible) }
    let(:finished) { Runs::AnsibleWork::Recap.new(ok: 3, changed: 2, unreachable: 0, failed: 0) }

    before do
      vm_access!
      allow(Runs::VolumeAnsible).to receive(:new).and_return(ansible)
    end

    # What an attached volume's Delete does around its apply once it can work (VOLUME-DELETE-ATTACHED): it is refused
    # before any of it until then (below), so that refusal is off here, and the plan has the volume on no VM.
    before { allow_any_instance_of(ChangeRequest).to receive(:attached_delete).and_return(nil) } # rubocop:disable RSpec/AnyInstance

    def deleting = approved("volume_delete", [ { "write" => values.merge("volumes" => []) } ], plan(%w[delete], attached: false))

    it "unmounts it after CI and before the merge, then applies the one deletion and the detach" do
      allow(ansible).to receive(:unmount) do
        expect(merge).not_to have_been_requested
        finished
      end
      change = deleting
      expect(apply!(change).state).to eq("applied")
      expect(ansible).to have_received(:unmount).with(anything, anything, "legacy/fleet", "db-1", "data").once
      expect(Runs::VolumeAnsible).to have_received(:new).with(run: change.apply_run, credentials: hash_including("vm_access"), ssh_user: "opsuser")
      expect(lines(change.apply_run)).to include("Unmounted data on db-1 and dropped its fstab line.")
      expect(tool_calls("terraform", "apply").size).to eq(1)
      expect(Run.where(job_type: "volumes")).to be_empty
    end

    it "records the unmount, then the deletion with its merge", :records_steps do
      allow(ansible).to receive(:unmount).and_return(finished)
      change = deleting
      apply!(change)
      expect(steps_of(change)).to eq([ "final_checks done", "unmount_volume done", "delete_disk done" ])
    end

    it "merges nothing when the unmount fails or prints no recap, and says main lacks the volume when it was merged already" do
      allow(ansible).to receive(:unmount).and_return(Runs::AnsibleWork::Recap.new(ok: 1, changed: 0, unreachable: 0, failed: 1, status: 2))
      change = deleting
      expect(apply!(change).failure).to eq("couldn't unmount data on db-1: 0 unreachable, 1 failed: nothing was merged or applied. Read the log, then try again")
      expect(merge).not_to have_been_requested
      expect(change).not_to be_untouched # recorded before the disconnect was tried
      allow(ansible).to receive(:unmount).and_return(nil)
      expect(again!(change).failure).to eq("couldn't unmount data on db-1: nothing was merged or applied. Read the log, then try again")
      change.update_columns(state: "applying", failure: nil, merge_sha:, merged_at: Time.current, approved_head_sha: merge_sha) # Plan again planned main
      change.apply_run.update_columns(state: "queued")
      expect(apply!(change).failure).to eq("couldn't unmount data on db-1: nothing was applied, but main no longer declares the volume, so its root's plans are refused: " \
                                           "revert its pull request on GitHub")
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "mounts the volume again when the merge is refused after the unmount, and says it stays unmounted when main moved after the merge" do
      allow(ansible).to receive(:unmount).and_return(finished)
      change = deleting
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 405, body: { message: "Base branch was modified" }.to_json, headers: { "Content-Type" => "application/json" })
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: { merged: false, mergeable: true, head: { sha: "b" * 40 } }.to_json,
                                                                                                    headers: { "Content-Type" => "application/json" })
      apply!(change)
      expect(change.state).to eq("waiting_for_approval")
      expect(change.failure).to end_with("data on db-1 was unmounted for the Delete: a volumes run of its own mounts it again.")
      expect(Run.find_by!(job_type: "volumes").parameters).to eq("tenant" => "legacy/fleet", "instance" => "db-1")
      expect(lines(change.apply_run)).to include("Mounting db-1's volumes again with Ansible, in a run of its own.")
      allow(Runs).to receive(:mount_volumes!).and_raise(ActiveRecord::ConnectionTimeoutError)
      change.update_columns(state: "applying", failure: nil, approved_plan_hash: change.plan_hash, approved_head_sha: "b" * 40, approved_base_sha: main_sha)
      change.apply_run.update_columns(state: "queued")
      expect(apply!(change).failure).to end_with("data on db-1 was unmounted for the Delete, and its volumes run couldn't start (ConnectionTimeoutError): mount it again with " \
                                                 "sudo opw-volume data <unit> on the instance.")
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "says the volume stays unmounted when main moved after the merge" do
      allow(ansible).to receive(:unmount).and_return(finished)
      change = deleting
      answer("parent", "d" * 40) # main moved under the merge
      expect(apply!(change).state).to eq("waiting_for_approval")
      expect(lines(change.apply_run).last).to eq("Failed: main moved after the approved plan: nothing was applied, and the new plan waits for approval. data on db-1 was unmounted " \
                                                 "for the Delete and stays so: main no longer declares it, and approving the new plan deletes it")
      expect(ChangePage.new(change).notice.now).to eq("Something changed since you approved, so nothing more was done. Check it and approve again. Volume data is disconnected from db-1 until this is approved.")
    end

    it "leaves the volume unmounted, mounting nothing, while the merge waits" do
      allow(ansible).to receive(:unmount).and_return(finished)
      change = deleting
      allow_any_instance_of(Runs::ApplyJob).to receive(:merge!).and_raise(Runs::Parked.new(30.seconds)) # rubocop:disable RSpec/AnyInstance
      apply!(change)
      expect(change.state).to eq("applying")
      expect(Run.where(job_type: "volumes")).to be_empty
    end

    it "fails the change, mounting the volume again, when the merge hits an error after the unmount" do
      allow(ansible).to receive(:unmount).and_return(finished)
      change = deleting
      allow_any_instance_of(Runs::ApplyJob).to receive(:merge!).and_raise(KeyError) # rubocop:disable RSpec/AnyInstance
      expect(apply!(change).failure).to eq("the worker hit an error (KeyError) data on db-1 was unmounted for the Delete: a volumes run of its own mounts it again.")
    end

    it "checks main's services file again just before the unmount" do
      allow(ansible).to receive(:unmount).and_return(finished)
      services = fake.join("files", Generated::ServicesFile.path_for("legacy/fleet", "db-1"))
      services.dirname.mkpath
      services.write("generated\n")
      allow(ServiceCatalog).to receive(:new).and_return(instance_double(ServiceCatalog, entries: {}))
      allow(Generated::ServicesFile).to receive(:read).and_return("postgres" => { "data_dir" => "/srv/data/postgresql/17" }, "docker" => {})
      change = deleting
      expect(apply!(change).failure).to eq("postgres's data_dir on main is on /srv/data: it can't be deleted while a service uses it; nothing was merged or applied. " \
                                           "Read the log, then try again")
      allow(Generated::ServicesFile).to receive(:read).and_raise(ServiceCatalog::Invalid, "edited")
      expect(again!(change).failure).to start_with("db-1's services file on main doesn't check (edited), so whether a service uses /srv/data isn't known")
      allow(Generated::ServicesFile).to receive(:read).and_return("docker" => { "data_root" => "/srv/database" })
      expect(again!(change).state).to eq("applied")
      expect(ansible).to have_received(:unmount).once
    end

    # VOLUME-ROLES (review of #354): a placement, read with main's own catalog, stops the Delete at apply too.
    it "refuses a Delete at apply when main's services file places a service's data on the volume, with main's catalog" do
      allow(ansible).to receive(:unmount).and_return(finished)
      catalog = ServiceCatalog.new(Rails.root.join(".."))
      %w[docker postgres].each do |role|
        meta = fake.join("files/ansible/roles/#{role}/meta/console.yml")
        meta.dirname.mkpath
        FileUtils.cp(Rails.root.join("../ansible/roles/#{role}/meta/console.yml"), meta)
      end
      services = { "docker" => {}, "postgres" => { "app_user" => "app", "app_databases" => [ "app" ], "app_password" => { "secret" => "APP_PG_PASSWORD" }, "data_volume" => "data" } }
      file = Generated::ServicesFile.new(tenant: "legacy/fleet", name: "db-1", services:, catalog:)
      fake.join("files", file.path).dirname.mkpath
      fake.join("files", file.path).write(file.content)
      change = deleting
      expect(apply!(change).failure).to eq("PostgreSQL data directory on main is on /srv/data: it can't be deleted while a service uses it; nothing was merged or applied. " \
                                           "Read the log, then try again")
      expect(ansible).not_to have_received(:unmount)
    end

    it "fails when Instance access isn't set up or its credential can't be opened" do
      change = deleting
      access = Integration.for("vm_access")
      allow(Integration).to receive(:for).and_call_original
      allow(Integration).to receive(:for).with("vm_access").and_return(access)
      allow(access).to receive(:credential).and_raise(CredentialBox::Unreadable)
      expect(apply!(change).failure).to eq("a saved credential can't be opened by this worker: test the integrations in Settings")
      access.destroy!
      allow(Integration).to receive(:for).with("vm_access").and_call_original
      expect(again!(change).failure).to eq("Instance access is not set up in Settings, Integrations: a volume's Delete unmounts it first")
    end
  end

  # A plan has no size for an attached volume, so the run reads it from vSphere next; both parts for real.
  it "keeps the last size read when a plan's own reading fails, and drops it once the volume is on another instance" do
    refresh = lambda do |json|
      plan_json(json)
      Runs::PlanJob.perform_now(Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", **Run.starter_columns(operator)).id)
      Volume.find_by!(path:)
    end
    unchanged = -> { plan(%w[no-op], after: 100, real: 0) }
    esxi.sizes = [ 90 ]
    expect(refresh.(unchanged.())).to have_attributes(real_gb: 90, attached_to: "db-1", stale?: true)
    esxi.errors[:attached_disk_gb] = VsphereGuestinfo::Error.new("the host answered HTTP 500")
    expect(refresh.(unchanged.())).to have_attributes(real_gb: 90, stale?: true)
    grown = plan(%w[no-op], before: 200, real: 0) # a Grow applied since: 90 GB isn't its size, and no failure either
    expect(refresh.(grown)).to have_attributes(real_gb: nil, recorded_gb: 200, stale?: false)
    refresh.(unchanged.())
    Volume.find_by!(path:).update!(real_gb: 90)
    moved = unchanged.()
    moved["prior_state"]["values"]["root_module"]["child_modules"].sole["address"] = "module.web-1"
    expect(refresh.(moved)).to have_attributes(real_gb: nil, attached_to: "web-1", stale?: false)
    esxi.errors = {}
    esxi.sizes = [ 0 ]
    Volume.find_by!(path:).update!(real_gb: 90)
    expect(refresh.(moved)).to have_attributes(real_gb: nil) # vSphere answered, with nothing
  end

  it "deletes an unattached volume with no unmount" do
    unattached = "volumes/web-old/data.vmdk"
    change = approved("volume_delete", [ { "volumes" => { "name" => "web-old", "volumes" => [] } } ], plan(%w[delete], attached: false, file_path: unattached), volume: unattached)
    expect(apply!(change).state).to eq("applied")
    expect(tool_calls("terraform", "apply").size).to eq(1)
  end

  # Every way a Delete can stop and be tried again (VOLUME-DELETE-ATTACHED, its table).
  describe "an unattached volume's Delete, tried again" do
    let(:loose) { "volumes/web-old/data.vmdk" }
    let(:deletes) { plan(%w[delete], attached: false, file_path: loose) }
    let(:change) { approved("volume_delete", [ { "volumes" => { "name" => "web-old", "volumes" => [] } } ], deletes, volume: loose) }
    let(:job) { Runs::ApplyJob.new }

    # The volume neither in the commit nor in Terraform's refreshed state, and (gone) not on the datastore.
    def nothing_left(gone: true, extra: [])
      json = deletes.deep_dup
      json["resource_changes"] = extra
      json["prior_state"]["values"]["root_module"]["resources"] = []
      esxi.gone = gone
      json
    end

    def pull(**values)
      body = { merged: false, state: "open", mergeable: true, base: { ref: "main" }, head: { sha: "b" * 40, ref: change.branch, repo: { full_name: "hostilecity/op-works" } } }.merge(values)
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" })
    end

    # The apply run ended without its job, as when the worker died.
    def died(**values)
      change.apply_run.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current)
      change.update_columns(state: "failed", failure: "interrupted", **values)
      change
    end

    def try_again!
      expect(change.reload.plan_again!(actor: operator)).to be(true)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
      change.reload
    end

    # The pushed branch, checked out over main.
    def at_branch(main: main_sha, branch: "b" * 40)
      answer("head", main)
      answer("branch_head", branch)
      yield
      answer("head", merge_sha)
    end

    it "goes on with its approval when the worker died before the merge and the plan is the same" do
      first = died.apply_run
      pull
      at_branch { expect(try_again!).to have_attributes(state: "applying", approved_plan_hash: change.plan_hash, approved_by_label: operator.email, failure: nil, merge_sha: nil) }
      expect(change.apply_run).not_to eq(first)
      expect(lines(Run.where(job_type: "propose").last).last).to end_with("It's the plan that was approved: the Delete goes on.")
      expect(merge).not_to have_been_requested
      expect(apply!(change)).to have_attributes(state: "applied", merge_sha:)
      expect(merge).to have_been_requested.once
      expect(tool_calls("terraform", "apply").size).to eq(1)
    end

    it "waits for a new approval when the plan changed meanwhile" do
      died
      pull
      plan_json(deletes.merge("output_changes" => { "address" => { "actions" => %w[update] } }))
      at_branch { expect(try_again!).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil, approved_at: nil, head_sha: "b" * 40) }
      expect(Run.where(job_type: "apply").count).to eq(1)
    end

    it "asks GitHub each time, also after a try whose plan was refused, and ends when its pull request was closed" do
      died
      pull
      other = { "address" => "module.lb.cloudflare_record.this[0]", "module_address" => "module.lb", "mode" => "managed", "type" => "cloudflare_record", "change" => { "actions" => %w[update] } }
      plan_json(plan(%w[delete], attached: false, file_path: loose, extra: [ other ]))
      at_branch { expect(try_again!).to have_attributes(state: "failed", replan_head_sha: "b" * 40, plan_again?: true, failure: include("put fleet (Legacy) back as it should be first, then try again"), put_back_root: "legacy/fleet") }
      plan_json(deletes)
      at_branch { expect(try_again!).to have_attributes(state: "applying", replan_head_sha: nil) }
      died
      pull(state: "closed")
      expect(try_again!).to have_attributes(state: "failed", plan_again?: false, failure: start_with("pull request #42 was closed on GitHub"))
    end

    # Its head's plan would undo what was applied since, and be refused each time.
    it "ends when main moved since the approval, rather than be tried again for nothing" do
      died
      pull
      at_branch(main: "e" * 40) do
        expect(try_again!).to have_attributes(state: "failed", plan_again?: false, approved_plan_hash: nil,
                                              failure: "main changed after this was approved, so it can't go on: the console closes pull request #42. If the volume is still there, delete it again")
      end
      expect(tool_calls("terraform")).to be_empty
      expect(Run.where(job_type: "pull_close").count).to eq(1)
      expect(ChangeRequest.pending).to be_empty # so it can be deleted again
    end

    it "ends when its branch isn't at the commit that was approved" do
      died
      pull
      at_branch(branch: "d" * 40) { expect(try_again!).to have_attributes(state: "failed", plan_again?: false, failure: start_with("console/change-1 is at ddddddd, not the bbbbbbb the console pushed")) }
      expect(Run.where(job_type: "apply").count).to eq(1)
    end

    it "waits for a new approval when the volume is gone but the head's plan does something else" do
      died
      pull
      plan_json(nothing_left.merge("output_changes" => { "address" => { "actions" => %w[update] } }))
      at_branch { expect(try_again!).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil) }
      expect(Run.where(job_type: "apply").count).to eq(1)
    end

    # One of an attached volume, from before that was refused, has its own ways (VolumeSequence): none of these.
    it "is never one of an attached volume's" do
      attached = change
      attached.update_columns(files: [ { "write" => values.merge("volumes" => []) } ], target_path: "tf-config/projects/fleet/instance_db-1.tf")
      allow(job).to receive(:volume_guest).and_return(esxi)
      expect(job.send(:gone_already?, attached, Runs::TerraformPlan.new(nothing_left))).to be(false)
      propose = Runs::ProposeJob.new
      expect(propose.send(:approved_delete?, attached)).to be(false)
      propose.instance_variable_set(:@volume_gone, true)
      expect(propose.send(:goes_on?, attached, nil, Runs::TerraformPlan.new(nothing_left), nil)).to be(false)
      died
      pull
      expect(try_again!).to have_attributes(state: "failed", plan_again?: false, failure: "pull request #42 wasn't merged: the console closes it; make a new request")
    end

    it "plans main when it turns out to be merged, or was merged and not applied" do
      died
      pull(merged: true, state: "closed", merge_commit_sha: merge_sha)
      expect(try_again!).to have_attributes(state: "waiting_for_approval", merge_sha:, head_sha: merge_sha)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be_truthy
      expect(apply!(change).state).to eq("applied")
      expect(merge).not_to have_been_requested
    end

    it "is done, with no new approval, when the file was deleted but Terraform's state wasn't saved, or it went between the plan and the apply", :records_steps do
      answer("apply_fails", "")
      expect(apply!(change)).to have_attributes(state: "failed", merge_sha:, plan_again?: true)
      fake.join("apply_fails").delete
      plan_json(nothing_left)
      expect(try_again!).to have_attributes(state: "applying", merge_sha:, approved_by_label: operator.email)
      expect(lines(Run.where(job_type: "propose").last).last).to end_with("#{loose} was deleted already: the Delete goes on.")
      expect(apply!(change)).to have_attributes(state: "applied", failure: nil)
      expect(lines(change.apply_run)).to include("#{loose} was deleted already: nothing is left to delete.")
      expect(steps_of(change)).to eq([ "final_checks done", "delete_disk done gone_already" ])
      expect(ChangeSteps.new(change).to_a.last.note).to eq("It was deleted already")
      expect(merge).to have_been_requested.once
    end

    it "is done after its merge when the file was removed by hand after the approval" do
      change
      plan_json(nothing_left)
      expect(apply!(change)).to have_attributes(state: "applied", merge_sha:)
    end

    it "asks again when the volume is gone but the plan does something else" do
      change
      plan_json(nothing_left.merge("output_changes" => { "address" => { "actions" => %w[update] } }))
      expect(apply!(change)).to have_attributes(state: "waiting_for_approval", failure: nil)
      expect(lines(change.apply_run).last).to include("the merged commit's plan isn't the approved one")
    end

    it "stops when the file is on the datastore but not in Terraform's state, and never deletes it" do
      change
      plan_json(nothing_left(gone: false))
      expect(apply!(change)).to have_attributes(state: "failed", plan_again?: true, failure: "#{loose} is on the datastore, but Terraform's state doesn't have it, so this Delete can't delete it. " \
                                                                                         "If nothing uses it, delete it in ESXi's host client, then try again. Nothing was changed")
      expect(tool_calls("terraform", "apply")).to be_empty
      expect(esxi.called.uniq).to eq(%i[file?])
      esxi.gone = true
      expect(try_again!.state).to eq("applying")
      expect(apply!(change).state).to eq("applied")
    end

    it "fails, to be tried again, when vSphere can't say whether the file is there" do
      change
      plan_json(nothing_left)
      esxi.errors = { file?: Integrations::Http::Unreachable.new("esxi.lan didn't answer") }
      expect(apply!(change)).to have_attributes(state: "failed", plan_again?: true, failure: "couldn't look for #{loose} on the datastore (esxi.lan didn't answer): nothing was changed")
    end

    it "takes a volume for gone only when the commit, Terraform's state and every instance are without it" do
      gone = ->(json) { job.send(:gone_already?, change, Runs::TerraformPlan.new(json)) }
      allow(job).to receive(:volume_guest).and_return(esxi)
      expect(gone.(nothing_left)).to be(true)
      in_state = nothing_left.merge("prior_state" => deletes["prior_state"])
      declared = nothing_left.merge("planned_values" => plan(%w[update], attached: false, file_path: loose)["planned_values"])
      attached = nothing_left
      attached["prior_state"]["values"]["root_module"]["child_modules"] = plan(%w[delete], file_path: loose).dig("prior_state", "values", "root_module", "child_modules")
      expect([ in_state, declared, attached ].map(&gone)).to eq([ false, false, false ])
    end
  end

  describe "the plan check" do
    let(:other) { { "address" => "module.lb.cloudflare_record.this[0]", "module_address" => "module.lb", "mode" => "managed", "type" => "cloudflare_record", "change" => { "actions" => %w[update] } } }

    def refused(json)
      ChangeRequest.update_all(state: "rejected")
      apply!(approved("volume_delete", [ { "volumes" => { "name" => "db-1", "volumes" => [] } } ], json)).failure
    end

    it "refuses a Grow whose plan leaves the disk alone, or changes anything else" do
      leaves = plan(%w[update])
      leaves["resource_changes"] = []
      change = grow_attached(leaves)
      expect(apply!(change).failure).to eq("the plan leaves #{path} alone: Terraform's state already records 200 GB, though vSphere may not have it (a grow that failed). " \
                                           "Grow it beyond 200 GB instead; nothing was changed")
      ChangeRequest.update_all(state: "rejected")
      change = grow_attached(plan(%w[update], after: 300, extra: [ other ]))
      expect(apply!(change).failure).to eq("a volume's Grow changes only #{path}, but the plan would update vsphere_virtual_disk.db-1_data and update module.lb.cloudflare_record.this[0]: " \
                                           "put the rest right by hand first, then try again; nothing was changed")
    end

    # Every VM's marker, created by the first plan of a root not applied since modules/vm took it, is harmless: a create
    # never replaces anything (VOLUME-REBUILD; review of #359).
    it "takes a rebuild marker's creation for nothing, beside a Grow or a Delete" do
      marker = { "address" => "module.lb.terraform_data.rebuild", "module_address" => "module.lb", "mode" => "managed", "type" => "terraform_data", "name" => "rebuild",
                 "change" => { "actions" => %w[create], "before" => nil, "after" => { "input" => nil }, "after_unknown" => {} } }
      expect(apply!(grow_attached(plan(%w[update], extra: [ marker ]))).state).to eq("applied")
      expect(refused(plan(%w[delete], attached: false, extra: [ marker ]))).to be_nil
      expect(ChangeRequest.order(:id).last.state).to eq("applied")
    end

    # One planned and approved before its plan was refused (VOLUME-DELETE-ATTACHED).
    it "refuses a Delete of an attached volume before the unmount, and one merged already says to put the volume back" do
      vm_access!
      allow(Runs::VolumeAnsible).to receive(:new)
      change = approved("volume_delete", [ { "volumes" => { "name" => "db-1", "volumes" => [] } } ], plan(%w[delete], extra: [ detach ]))
      change.update_columns(files: [ { "write" => values.merge("volumes" => []) } ], target_path: "tf-config/projects/fleet/instance_db-1.tf")
      expect(apply!(change).failure).to eq("Can't delete yet: volume data is attached to db-1: nothing was unmounted, merged or applied")
      expect(merge).not_to have_been_requested
      change.update_columns(state: "applying", failure: nil, merge_sha:, merged_at: Time.current, approved_head_sha: merge_sha)
      change.apply_run.update_columns(state: "queued")
      expect(apply!(change).failure).to end_with("The plan would delete volume #{path} while it is attached to db-1: refused. Nothing was changed. " \
                                                 "Main no longer declares volume data: revert pull request #42 on GitHub, then refresh and reject this change.")
      expect(Runs::VolumeAnsible).not_to have_received(:new)
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "refuses a Delete that deletes nothing, changes anything else, or deletes a file a VM still has" do
      tail = "put the rest right by hand first, then try again; nothing was changed"
      expect(refused(plan(%w[delete], attached: false, extra: [ other ]))).to eq("a volume's Delete changes only #{path}, but the plan would update module.lb.cloudflare_record.this[0]: #{tail}")
      expect(refused(plan(%w[delete]))).to eq("The plan would delete volume #{path} while it is attached to db-1: refused. Nothing was changed.")
      other_disk = { "address" => "vsphere_virtual_disk.db-1_logs", "mode" => "managed", "type" => "vsphere_virtual_disk",
                     "change" => { "actions" => %w[delete], "before" => { "vmdk_path" => "volumes/db-1/logs.vmdk", "size" => 5 }, "after" => nil } }
      expect(refused(plan(%w[delete], attached: false, extra: [ other_disk ]))).to include("The plan would delete volume volumes/db-1/logs.vmdk, which this change doesn't ask for")
      nothing = plan(%w[delete], attached: false)
      nothing["resource_changes"].shift
      expect(refused(nothing)).to eq("the plan doesn't delete #{path}: is it in Terraform's state? Nothing was changed")
      expect(refused(plan(%w[update], power: "poweredOff"))).to eq("the plan doesn't delete #{path}: is it in Terraform's state? Nothing was changed")
    end

    it "refuses an attached volume's grow while its instance runs in any other change's plan, an unattached Grow's included" do
      resize = ChangeRequest.create!(root: "legacy/fleet", title: "Resize", state: "waiting_for_approval", plan_hash: "x", head_sha: "b" * 40, base_sha: main_sha, pr_number: 42,
                                     branch: "console/change-1", kind: "resize", files: [ { "write" => values } ], **ChangeRequest.requested_by(operator))
      job = Runs::ApplyJob.new
      expect { job.send(:refuse_disk_changes!, Runs::TerraformPlan.new(plan(%w[update])), resize) }.to raise_error(Runs::Failure, /isn't powered off/)
      unattached = ChangeRequest.new(root: "legacy/fleet", kind: "volume_grow", volume_path: path, files: [ { "volumes" => { "name" => "db-1", "volumes" => [ data.merge("size_gb" => 200) ] } } ])
      expect { job.send(:refuse_disk_changes!, Runs::TerraformPlan.new(plan(%w[update])), unattached) }.to raise_error(Runs::Failure, /isn't powered off/)
    end
  end

  # A new volume's folder (Runs::VolumeFolders): the provider fails when it is there already, so the worker makes it.
  describe "a new volume's folder" do
    let(:folder) { "volumes/db-1" }
    let(:logs) { { "name" => "logs", "size_gb" => 5, "unit" => 2, "path" => "volumes/db-1/logs.vmdk", "create_directories" => false } }

    # An Add of the volume, whose plan makes its file and attaches it.
    def adding(volume = logs, makes: false)
      disks = [ { "label" => "disk0", "size" => 60 }, { "label" => "volume-data", "attach" => true, "path" => path, "unit_number" => 1 } ]
      vm = detach({}, disks: [ *disks, { "label" => "volume-logs", "attach" => true, "path" => volume["path"], "unit_number" => 2 } ])
      json = plan(%w[create])
      disk = { "address" => "vsphere_virtual_disk.db-1_logs", "mode" => "managed", "type" => "vsphere_virtual_disk",
               "change" => { "actions" => %w[create], "before" => nil, "after" => { "vmdk_path" => volume["path"], "size" => 5, "type" => "thin", "datastore" => "datastore1", "create_directories" => makes }, "after_unknown" => {} } }
      vm["change"]["after_unknown"] = { "disk" => [ {}, {}, {} ] }
      json.merge("resource_changes" => [ disk, vm ])
    end

    def add(volume = logs, **) = approved("volume_add", [ { "write" => values.merge("volumes" => [ data, volume ]) } ], adding(volume, **), volume: nil)

    # What was called when terraform apply ran: the folder is there by then.
    def folders_at_apply
      at = nil
      allow_any_instance_of(Runs::ApplyJob).to receive(:terraform_apply).and_wrap_original { |original, *args| (at = esxi.folders.dup) && original.call(*args) }
      yield
      at
    end

    it "is made just before the apply, the same when another volume is in it already" do
      expect(folders_at_apply { expect(apply!(add)).to have_attributes(state: "applied", failure: nil) }).to eq([ folder ])
      expect(lines(ChangeRequest.last.apply_run)).to include("Made the folder volumes/db-1 on the datastore.")
      ChangeRequest.delete_all
      expect(folders_at_apply { expect(apply!(add).state).to eq("applied") }).to eq([ folder ])
      expect(lines(ChangeRequest.last.apply_run)).to include("The folder volumes/db-1 is on the datastore already.")
      expect(esxi.called).to eq(%i[make_folder make_folder])
    end

    it "stops the apply when the host refuses it, and Try again goes on" do
      esxi.errors = { make_folder: [ VsphereGuestinfo::Fault.new("the host answered HTTP 500: Permission to perform this operation was denied.") ] }
      change = apply!(add)
      expect(change).to have_attributes(state: "failed", plan_again?: true)
      expect(change.failure).to eq("couldn't make the folder for volumes/db-1/logs.vmdk on the datastore (the host answered HTTP 500: Permission to perform this operation was denied.): nothing was applied. " \
                                   "The vSphere account needs Datastore > Low level file operations")
      expect(tool_calls("terraform", "apply")).to be_empty
      expect(again!(change).state).to eq("applied")
    end

    # One opened before the console wrote false: main's file would say true.
    describe "that Terraform would make" do
      let(:former) { logs.except("create_directories") }
      let(:words) { "logs can't be made: this was written before the console could add a volume to a folder that is there." }

      it "is left to it when it isn't there, and refused before the merge when it is" do
        change = apply!(add(former, makes: true))
        expect(change).to have_attributes(state: "applied")
        expect(esxi.called.uniq).to eq(%i[folder?])
        ChangeRequest.delete_all
        WebMock.reset_executed_requests!
        esxi.folders = [ folder ]
        change = apply!(add(former, makes: true))
        expect(change).to have_attributes(state: "waiting_for_approval", merge_sha: nil, failure: "#{words} Reject this change, then ask for it again. Nothing was merged")
        expect(merge).not_to have_been_requested
        expect(change.reject!(actor: operator)).to be_truthy
      end

      it "waits for approval again when vSphere can't be asked before the merge" do
        esxi.errors = { folder?: [ Integrations::Http::Unreachable.new("esxi.lan didn't answer") ] }
        change = apply!(add(former, makes: true))
        expect(change).to have_attributes(state: "waiting_for_approval", merge_sha: nil, approved_plan_hash: nil,
                                          failure: "couldn't look for a volume's folder on the datastore (esxi.lan didn't answer): nothing was merged. Approve it again once vSphere answers")
        expect(merge).not_to have_been_requested
        expect(change.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true)).to be_truthy
        expect(apply!(change.reload).state).to eq("applied")
      end

      it "is refused at Try again too, once merged, before anything waits for approval" do
        esxi.folders = [ folder ]
        change = add(former, makes: true)
        change.update_columns(state: "failed", merge_sha:, merged_at: 1.hour.ago)
        expect(change.plan_again!(actor: operator)).to be(true)
        Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
        expect(change.reload).to have_attributes(state: "failed", failure: "#{words} Revert pull request #42 on GitHub, then refresh, reject this change and ask for it again. Nothing was applied")
        esxi.folders = []
        change.plan_again!(actor: operator)
        Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
        expect(change.reload).to have_attributes(state: "waiting_for_approval", failure: nil)
      end

      it "is refused for a request with two, one of which would find the other's" do
        change = ChangeRequest.new(kind: "request", root: "legacy/fleet", target_path: "tf-config/projects/fleet/instance_db-1.tf",
                                   files: [ { "write" => values.merge("volumes" => [ data, former, { "name" => "old", "path" => "volumes/db-1/old.vmdk" } ]) }, { "volumes" => { "name" => "db-1", "volumes" => [], "attaches" => [ "volumes/db-1/old.vmdk" ] } } ])
        expect(change.new_volumes).to eq([ data, former ]) # not the one its name's retired instance kept
        job = Runs::ApplyJob.new
        allow(job).to receive(:volume_guest).and_return(esxi)
        expect(job.send(:stuck_volumes, change.new_volumes.to_h { [ _1["path"], true ] })).to eq([ path, former["path"] ])
        expect(job.send(:stuck_volumes, { path => true })).to be_empty
        esxi.errors = { folder?: VsphereGuestinfo::Error.new("no answer") }
        expect { job.send(:stuck_volumes, { path => true }) }.to raise_error(Runs::Failure, "couldn't look for a volume's folder on the datastore (no answer): nothing was changed")
      end

      it "is merged already: nothing is applied, and once it is reverted on GitHub it can be rejected" do
        esxi.folders = [ folder ]
        change = add(former, makes: true)
        change.update_columns(merge_sha:, merged_at: 1.hour.ago, approved_head_sha: merge_sha)
        expect(apply!(change)).to have_attributes(state: "failed", plan_again?: true, put_back?: false,
                                                  failure: "#{words} Revert pull request #42 on GitHub, then refresh, reject this change and ask for it again. Nothing was applied")
        expect(tool_calls("terraform", "apply")).to be_empty
        expect(change.reject!(actor: operator)).to be(false)

        volume = Volume.create!(tenant: "legacy/fleet", address: "vsphere_virtual_disk.db-1_logs", path: former["path"], name: "logs", declared_gb: 5, instance_name: "db-1", observed_at: Time.current)
        Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", started_at: Time.current, **Run.starter_columns(operator))
        expect(change.reload.put_back?).to be(false) # main still has it
        volume.update!(removed_at: Time.current)
        expect(change).to have_attributes(put_back?: true, undone_add?: true)
        page = ChangePage.new(change)
        expect([ page.notice.now, page.reject_words, page.try_again? ]).to eq([ "It was reverted, so there's nothing left of it. Reject this change.", "It was reverted already.", false ])
        expect(change.plan_again!(actor: operator)).to be(false)
        expect(change.reject!(actor: operator)).to be_truthy
        expect(ChangeRequest.pending).to be_empty
      end

      it "of a request that is merged waits for its instance to be gone too" do
        change = ChangeRequest.new(kind: "request", root: "legacy/fleet", state: "failed", merge_sha:, merged_at: 1.hour.ago, target_path: "tf-config/projects/fleet/instance_db-1.tf", files: [ { "write" => values.merge("volumes" => [ data ]) } ])
        Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", started_at: Time.current, **Run.starter_columns(operator))
        instance = Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1")
        expect(change.undone_add?).to be(false)
        instance.update!(removed_at: Time.current)
        expect(change.undone_add?).to be(true)
        change.files = [ { "write" => values } ] # with no volume, never
        expect([ change.undone_add?, change.new_volumes ]).to eq([ false, [] ])
      end
    end
  end

  describe "the propose run" do
    let(:held) { Generated::VolumesFile.new(tenant: "legacy/fleet", name: "web-old", volumes: [ { "name" => "data", "size_gb" => 50, "path" => "volumes/web-old/data.vmdk" }, { "name" => "logs", "size_gb" => 3, "path" => "volumes/web-old/logs.vmdk" } ]) }

    before do
      stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
        .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
      FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
      fake.join("files", held.path).write(held.content)
    end

    def propose(kind, files, volume)
      change = ChangeRequest.propose!(root: "legacy/fleet", title: kind, files:, actor: operator, kind:, volume_path: volume)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
      change.reload
    end

    it "refuses at propose a Delete of an attached volume, before anything is approved, unmounted or merged" do
      file = Generated::InstanceFile.new(tenant: "legacy/fleet", **values.merge("volumes" => [ data ]).symbolize_keys)
      fake.join("files", file.path).write(file.content)
      plan_json(plan(%w[delete], extra: [ detach ]))
      change = propose("volume_delete", [ { "write" => values.merge("volumes" => []) } ], path)
      expect(change.state).to eq("failed")
      expect(change.failure).to end_with("The plan would delete volume #{path} while it is attached to db-1: refused. Nothing was changed.")
      expect(merge).not_to have_been_requested
    end

    # An instance created from an image: Terraform matches its disks by position (Runs::TerraformPlan#added_ahead).
    it "refuses, at propose and at apply, an Add that puts the volume ahead of one the instance has" do
      write = values.merge("image_ovf" => "/rails/storage/images/a.ova")
      logs = { "name" => "logs", "size_gb" => 5, "unit" => 2, "path" => "volumes/db-1/logs.vmdk" }
      file = Generated::InstanceFile.new(tenant: "legacy/fleet", **write.merge("volumes" => [ logs ]).symbolize_keys)
      fake.join("files", file.path).write(file.content)
      disk = ->(name, unit, uuid) { { "label" => "volume-#{name}", "attach" => true, "path" => "volumes/db-1/#{name}.vmdk", "unit_number" => unit, "uuid" => uuid } }
      adding = plan(%w[create])
      adding["resource_changes"] = [ detach({ "ovf_deploy" => [ { "local_ovf_path" => "/rails/storage/images/a.ova" } ] }, disks: [ { "label" => "disk0", "size" => 60 }, disk.("data", 1, "u-1"), disk.("logs", 2, nil) ]) ]
      adding["resource_changes"].sole["change"]["before"]["disk"] = [ { "label" => "disk0", "size" => 60 }, disk.("logs", 2, "u-1") ]
      adding["resource_changes"].sole["change"]["after_unknown"] = { "disk" => [ {}, {}, { "uuid" => true } ] }
      words = %("volume-data" would be added ahead of "volume-logs", and Terraform would change the wrong disk)
      files = [ { "write" => write.merge("volumes" => [ data, logs ]) } ]
      plan_json(adding)
      proposed = propose("volume_add", files, nil)
      expect(proposed).to have_attributes(state: "failed", failure: include(words))
      proposed.update!(state: "rejected")
      change = approved("volume_add", files, adding, volume: nil)
      expect(apply!(change).failure).to include(words)
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "writes an unattached volume's grow and delete from main's volumes file, after reading its size from vSphere" do
      plan_json(plan(%w[update], before: 50, after: 80, attached: false, file_path: "volumes/web-old/data.vmdk"))
      esxi.sizes = [ 50 ]
      grown = propose("volume_grow", [ { "volumes" => { "name" => "web-old", "volumes" => [ { "name" => "data", "size_gb" => 80, "path" => "volumes/web-old/data.vmdk" } ] } } ], "volumes/web-old/data.vmdk")
      expect(grown).to have_attributes(state: "waiting_for_approval", failure: nil)
      expect(grown.files.sole.dig("volumes", "volumes")).to eq([ { "name" => "data", "size_gb" => 80, "path" => "volumes/web-old/data.vmdk" }, held.volumes.last ])
      expect(lines(Run.where(job_type: "propose").last)).to include("vSphere has volumes/web-old/data.vmdk at 50 GB.")
      grown.update!(state: "rejected")
      plan_json(plan(%w[delete], attached: false, file_path: "volumes/web-old/data.vmdk"))
      deleted = propose("volume_delete", [ { "volumes" => { "name" => "web-old", "volumes" => [] } } ], "volumes/web-old/data.vmdk")
      expect(deleted.files.sole.dig("volumes", "volumes")).to eq([ held.volumes.last ])
      deleted.update!(state: "rejected")
      gone = propose("volume_delete", [ { "volumes" => { "name" => "web-old", "volumes" => [] } } ], "volumes/web-old/other.vmdk")
      expect(gone.failure).to eq("#{held.path} on main doesn't hold volumes/web-old/other.vmdk: nothing was pushed")
    end

    it "takes a Delete whose file was removed by hand, and one still on the datastore only once it is gone" do
      loose = "volumes/web-old/data.vmdk"
      json = plan(%w[delete], attached: false, file_path: loose)
      json["resource_changes"] = []
      json["prior_state"]["values"]["root_module"]["resources"] = []
      plan_json(json)
      files = [ { "volumes" => { "name" => "web-old", "volumes" => [] } } ]
      expect(propose("volume_delete", files, loose)).to have_attributes(state: "failed", replan_head_sha: "b" * 40, replan?: true, failure: start_with("#{loose} is on the datastore"))
      ChangeRequest.update_all(state: "rejected")
      esxi.gone = true
      deleted = propose("volume_delete", files, loose)
      expect(deleted).to have_attributes(state: "waiting_for_approval", failure: nil)
      expect(deleted.plan_facts["effects"].map { _1["text"] || _1.values.last }).to eq([ "The disk was deleted already." ])
      expect(deleted.approve!(actor: operator, plan_hash: deleted.plan_hash)).to be_truthy
      answer("head", merge_sha)
      deleted.update_columns(branch: "console/change-1") # the one CI is stubbed for
      expect(apply!(deleted)).to have_attributes(state: "applied", merge_sha:)
    end

    it "refuses a grow to no more than vSphere's size before pushing" do
      esxi.sizes = [ 90 ]
      grown = propose("volume_grow", [ { "volumes" => { "name" => "web-old", "volumes" => [ { "name" => "data", "size_gb" => 80, "path" => "volumes/web-old/data.vmdk" } ] } } ], "volumes/web-old/data.vmdk")
      expect(grown.failure).to eq("vSphere has volumes/web-old/data.vmdk at 90 GB already: grow it beyond 90 GB. Nothing was changed")
      expect(tool_calls("git", "push")).to be_empty
    end
  end
end

require "rails_helper"

# A rebuild's apply (VOLUME-REBUILD, ADR 0017), against stand-ins for git, terraform and vSphere. Its plan replaces the
# VM alone, its volumes attached again at their units; anything else is refused. The worker shuts the instance down
# cleanly first and powers it on again if the apply fails (owner, 2026-12-21). Once applied, the volumes step runs
# first, always, and the services are installed again only once it has succeeded. A partial apply is finished by Plan
# again (review of #359). No host is reached.
RSpec.describe "Rebuild runs" do
  include_context "terraform stand-ins"

  let(:esxi) { FakeEsxi.new }
  let!(:instance) do
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 60,
                     guest_id: "debian11_64Guest", ovf_path: "/rails/storage/images/debian13-2026-w47/debian13-2026-w47.ova", disk_count: 2)
  end

  let(:merge_sha) { "c" * 40 }
  let(:path) { "volumes/db-1/data.vmdk" }
  let(:data) { { "name" => "data", "size_gb" => 100, "unit" => 1, "path" => path } }
  let(:values) do
    { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 60, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
      "image_ovf" => "/rails/storage/images/debian13-2026-w51/debian13-2026-w51.ova", "disk_uuid" => true, "volumes" => [ data ] }
  end
  let(:disks) { [ { "label" => "disk0", "size" => 60, "unit_number" => 0, "attach" => false }, { "label" => "volume-data", "size" => 100, "unit_number" => 1, "attach" => true, "path" => path } ] }
  let!(:checks) { stub_ci(ci_passed) }
  let!(:merge) do
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
  end

  before do
    answer("head", merge_sha)
    allow_any_instance_of(Runs::ApplyJob).to receive(:sleep) # rubocop:disable RSpec/AnyInstance
    allow(VsphereGuestinfo).to receive(:new).and_return(esxi)
    # Terraform's replace creates the new VM and boots it.
    allow_any_instance_of(Runs::ApplyJob).to receive(:terraform_apply).and_wrap_original { |original, *args| original.call(*args).tap { esxi.state = "poweredOn"; esxi.vm_id_now = "new-uuid" } } # rubocop:disable RSpec/AnyInstance,Style/Semicolon
  end

  # The old VM's MAC address, which ESXi generated, and the static one the rebuild's file sets (owner, 2026-12-21).
  let(:mac) { "00:0c:29:aa:bb:cc" }
  let(:assigned) { "00:50:56:00:00:07" }
  let(:old_card) { [ { "network_id" => "net", "mac_address" => mac, "use_static_mac" => false } ] }
  let(:new_card) { [ { "network_id" => "net", "mac_address" => assigned, "use_static_mac" => true } ] }

  def resource(address, type, actions, before, after, module_address: "module.db-1", name: nil)
    { "address" => address, "module_address" => module_address, "mode" => "managed", "type" => type, "name" => name,
      "change" => { "actions" => actions, "before" => before, "after" => after, "after_unknown" => {} } }.compact
  end

  # db-1's root replacing its VM through the marker: the new VM's disks (after), its static MAC address, its record
  # updated, and extra changes. marker: what state's marker holds.
  def plan(after: disks, extra: [], marker: nil)
    file_values = { "vmdk_path" => path, "size" => 100, "type" => "thin" }
    vm = { "address" => "module.db-1.vsphere_virtual_machine.this", "mode" => "managed", "type" => "vsphere_virtual_machine",
           "values" => { "id" => "old-uuid", "name" => "db-1", "power_state" => "on", "num_cpus" => 2, "memory" => 4096, "disk" => disks, "network_interface" => old_card } }
    rebuild = { "address" => "module.db-1.terraform_data.rebuild", "mode" => "managed", "type" => "terraform_data", "name" => "rebuild", "values" => { "input" => marker } }
    file = { "address" => "vsphere_virtual_disk.db-1_data", "mode" => "managed", "type" => "vsphere_virtual_disk", "values" => file_values }
    changes = [
      resource("module.db-1.terraform_data.rebuild", "terraform_data", %w[update], { "input" => marker }, { "input" => "1" }, name: "rebuild"),
      resource("module.db-1.vsphere_virtual_machine.this", "vsphere_virtual_machine", %w[delete create], { "id" => "old-uuid", "disk" => disks, "network_interface" => old_card },
               { "disk" => after, "network_interface" => new_card }),
      resource("module.db-1.cloudflare_record.this[0]", "cloudflare_record", %w[update], { "content" => "192.0.2.5" }, { "content" => nil })
    ]
    { "format_version" => "1.2", "configuration" => { "root_module" => { "module_calls" => { "db-1" => { "source" => "../../modules/vm" } } } },
      "prior_state" => { "values" => { "root_module" => { "resources" => [ file ], "child_modules" => [ { "address" => "module.db-1", "resources" => [ vm, rebuild ] } ] } } },
      "planned_values" => { "root_module" => { "resources" => [ file ] } }, "resource_changes" => changes + extra }
  end

  # The plan of Plan again after an apply that updated the marker and stopped: state holds the change's own marker, and
  # the VM is gone (vm: nil) or is the new one (vm: an id), with only its create and the record left.
  def finishing(vm: nil, record: %w[update], create: true)
    json = plan(marker: coming_id.to_s)
    child = json.dig("prior_state", "values", "root_module", "child_modules").first
    vm ? child["resources"].first["values"]["id"] = vm : child["resources"].shift
    json["resource_changes"] = [
      (resource("module.db-1.vsphere_virtual_machine.this", "vsphere_virtual_machine", %w[create], nil, { "disk" => disks, "network_interface" => new_card }) if create),
      resource("module.db-1.cloudflare_record.this[0]", "cloudflare_record", record, { "content" => "192.0.2.5" }, { "content" => nil })
    ].compact
    json
  end

  # What the earlier apply recorded of the VM it replaced.
  def recorded = { "id" => "old-uuid", "mac_address" => mac, "disks" => disks, "recorded_at" => 1.hour.ago.utc.iso8601 }

  # The next change's id (ChangeIds), which its marker names before it is made.
  def coming_id = @coming_id ||= next_change_id

  def approved(json, lost: nil)
    id = coming_id
    @coming_id = nil
    plan_json(json)
    fingerprint = Runs::TerraformPlan.new(json).fingerprint
    change = ChangeRequest.create!(id:, root: "legacy/fleet", title: "Rebuild db-1", state: "waiting_for_approval", plan_hash: fingerprint,
                                   head_sha: "b" * 40, base_sha: main_sha, pr_number: 42, branch: "console/change-1", kind: "rebuild",
                                   files: [ { "write" => values.merge("rebuild" => id.to_s, "mac_address" => assigned) } ], rebuild_data_lost: lost,
                                   **ChangeRequest.requested_by(operator))
    expect(change.approve!(actor: operator, plan_hash: fingerprint)).to be(true)
    change
  end

  def apply!(change)
    Runs::ApplyJob.perform_now(change.apply_run.id)
    change.reload
  end

  def again!(change)
    change.update_columns(state: "applying", failure: nil)
    change.apply_run.update_columns(state: "queued")
    apply!(change)
  end

  it "replaces the VM alone, then mounts its volumes in a run that installs its services again once they are mounted" do
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
    fake.join("files/tf-config/projects/fleet/instance_db-1.services.yml").write("docker: {}\n")
    change = apply!(approved(plan))
    expect(change).to have_attributes(state: "applied", services_plan_hash: Runs::ServicesPlan.for("docker: {}\n", merge_sha, nil).fingerprint)
    expect(tool_calls("terraform", "apply").size).to eq(1)
    expect(Run.find_by!(job_type: "volumes").parameters).to eq("tenant" => "legacy/fleet", "instance" => "db-1", "change_request" => change.id)
    expect(Run.where(job_type: "service_install")).to be_empty # not before the volumes are mounted
    expect(lines(change.apply_run)).to include("Checking db-1's volumes with Ansible, in a run of its own, which trusts its new SSH host key; its services are installed again once it succeeds.")
    expect(change.rebuild_identity).to include("id" => "old-uuid", "mac_address" => mac, "disks" => disks, "recorded_at" => be_present)
  end

  describe "its power sequence (owner, 2026-12-21)" do
    it "shuts the guest down cleanly, recording it, before the apply; once applied, clears the record and marks the new host key to be trusted" do
      allow(esxi).to receive(:shutdown_guest).and_wrap_original do |original, vm|
        expect(ChangeRequest.find_by!(kind: "rebuild").volume_powered_off_at).to be_present # recorded before the shutdown is asked
        expect(tool_calls("terraform", "apply")).to be_empty # and before the apply
        original.call(vm)
      end
      change = apply!(approved(plan))
      expect(change).to have_attributes(state: "applied", volume_powered_off_at: nil, host_key_retrust_at: be_present)
      expect(esxi.called).to eq(%i[power_state shutdown_guest power_state power_state tools_running?])
      expect(change.rebuild_identity).to include("id" => "old-uuid", "mac_address" => mac)
      expect(lines(change.apply_run)).to include("Shutting db-1's guest down for the rebuild.", "db-1 is powered off.", "db-1 has booted.")
      expect(lines(change.apply_run)).not_to include("Powered db-1 on.") # the apply booted the new VM
    end

    it "powers the instance on again when the apply fails, as Grow does, and marks no host key" do
      answer("apply_fails", "")
      change = apply!(approved(plan))
      expect(change).to have_attributes(state: "failed", volume_powered_off_at: nil, host_key_retrust_at: nil)
      expect(esxi.state).to eq("poweredOn")
      expect(lines(change.apply_run)).to include("Shutting db-1's guest down for the rebuild.", "Powered db-1 on.")
      expect(Run.where(job_type: %w[volumes service_install])).to be_empty
    end

    it "says so loudly, keeping the record, when the instance can't be powered on again" do
      answer("apply_fails", "")
      esxi.errors[:power_on] = VsphereGuestinfo::Error.new("the host's task failed: no")
      change = apply!(approved(plan))
      expect(change.failure).to start_with("db-1 is powered off: the apply didn't finish (terraform exited with status 1), and powering it on failed (the host's task failed: no). " \
                                           "Power it on in ESXi's host client now")
      expect(change.volume_powered_off_at).to be_present
      expect(change.with_power_note("x")).to eq("x. db-1 may be powered off: the worker powered it off for this rebuild. Plan again powers it on first, or power it on in ESXi's " \
                                                "host client and confirm on this change's page.")
      # Its next run powers it on first, saying for what.
      esxi.errors.clear
      esxi.state = "poweredOff"
      again!(change)
      expect(lines(change.apply_run)).to include("An earlier run powered db-1 off for this rebuild and didn't power it on again.", "Powered db-1 on.")
    end

    it "says so loudly when its power state can't be read after a failed apply" do
      answer("apply_fails", "")
      esxi.errors[:power_state] = [ nil, nil, VsphereGuestinfo::Error.new("no session") ]
      change = apply!(approved(plan))
      expect(change.failure).to start_with("db-1 may be powered off: the apply didn't finish (terraform exited with status 1), and its power state can't be read (no session)")
      expect(change.volume_powered_off_at).to be_present
    end

    it "leaves a new VM the failed apply booted as it is, marking its new host key to be trusted by the rebuild alone" do
      answer("apply_fails", "")
      allow_any_instance_of(Runs::ApplyJob).to receive(:terraform_apply).and_wrap_original { |original, *args| esxi.state = "poweredOn"; esxi.vm_id_now = "new-uuid"; original.call(*args) } # rubocop:disable RSpec/AnyInstance,Style/Semicolon
      change = apply!(approved(plan))
      expect(change).to have_attributes(state: "failed", volume_powered_off_at: nil, host_key_retrust_at: be_present)
      expect(esxi.called).not_to include(:power_on)
      expect(lines(change.apply_run)).to include("db-1 isn't the instance it was before this apply: its new SSH host key is trusted only by this rebuild's own volumes run.")
    end

    it "marks the host key when which VM it is can't be read after a failed apply" do
      answer("apply_fails", "")
      esxi.errors[:vm_id] = VsphereGuestinfo::Error.new("no session")
      change = apply!(approved(plan))
      expect(change).to have_attributes(state: "failed", host_key_retrust_at: be_present)
    end

    it "says the instance is gone when the apply destroyed it and created nothing, clearing the record, whether or not it was running" do
      answer("apply_fails", "")
      allow_any_instance_of(Runs::ApplyJob).to receive(:terraform_apply).and_wrap_original { |original, *args| esxi.state = nil; original.call(*args) } # rubocop:disable RSpec/AnyInstance,Style/Semicolon
      gone = "db-1 is gone: the apply destroyed it and didn't create the new instance (terraform exited with status 1). Its volumes are kept, detached. " \
             "Read this run's log, then Plan again on this change, which creates it"
      change = apply!(approved(plan))
      expect(change).to have_attributes(failure: gone, volume_powered_off_at: nil, host_key_retrust_at: be_present)

      change.update!(state: "rejected")
      esxi.state = "poweredOff" # off before the rebuild: no shutdown, and still said
      change = apply!(approved(plan))
      expect(change).to have_attributes(failure: gone, host_key_retrust_at: be_present)
      expect(esxi.called.count(:shutdown_guest)).to eq(1)
    end

    it "rebuilds an instance that was off without a shutdown, and powers on a new VM the apply left off" do
      esxi.state = "poweredOff"
      allow_any_instance_of(Runs::ApplyJob).to receive(:terraform_apply).and_call_original # rubocop:disable RSpec/AnyInstance
      change = apply!(approved(plan))
      expect(change).to have_attributes(state: "applied", volume_powered_off_at: nil)
      expect(esxi.called).not_to include(:shutdown_guest)
      expect(lines(change.apply_run)).to include("db-1 was off before the rebuild: the new instance starts once it is created.", "Powered db-1 on.")
      expect(Instance.find_by!(name: "db-1").stop_owed_for).to be_nil # by the plan it was on
    end

    # INSTANCE-POWER (owner, 2026-12-26).
    it "stops the new instance again once its services are installed, and not before" do
      esxi.state = "poweredOff"
      off = plan.deep_dup.tap { |found| found["resource_changes"].find { _1["type"] == "vsphere_virtual_machine" }["change"]["before"]["power_state"] = "off" }
      allow_any_instance_of(Runs::ApplyJob).to receive(:terraform_apply).and_call_original # rubocop:disable RSpec/AnyInstance
      change = apply!(approved(off))
      stops = Run.where(job_type: "power")
      expect(lines(change.apply_run)).to include("db-1 was off before this: it is stopped again once its services are installed.")
      expect([ change.state, Instance.find_by!(name: "db-1").stop_owed_for ]).to eq([ "applied", change.id ])
      ended = ->(type, state) { Run.create!(job_type: type, root: change.root, state:, failure_reason: ("exit_status" if state == "failed"), parameters: { "tenant" => change.root, "instance" => "db-1", "change_request" => change.id }, **Run.starter_columns(Audit::SYSTEM)) }
      later = -> { Runs.start_owed_stops! }
      change.update_columns(services_plan_hash: "a" * 64)
      ended.("volumes", "failed")
      expect(later.call).to eq(0)
      ended.("volumes", "succeeded")
      ended.("service_install", "failed")
      expect(later.call).to eq(0) # it stays on, to be tried again
      expect(stops).to be_empty

      ended.("service_install", "succeeded")
      expect([ later.call, later.call ]).to eq([ 1, 0 ])
      expect(stops.sole.parameters).to include("instance" => "db-1", "turn" => "off", "change_request" => change.id)

      # A services change that put them in counts too, and so do no services at all.
      Run.where(job_type: %w[power service_install]).delete_all
      Runs.owe_stops!(change, [ "db-1" ])
      ChangeRequest.new(root: change.root, kind: "services", title: "Services on db-1", state: "applied", files: [], target_path: "tf-config/tenants/#{change.root}/instance_db-1.services.yml", **ChangeRequest.requested_by(Audit::SYSTEM)).save!(validate: false)
      expect(later.call).to eq(1)
      stops.delete_all
      Runs.owe_stops!(change, [ "db-1" ])
      ChangeRequest.where(kind: "services").delete_all
      expect(later.call).to eq(0)
      change.update_columns(services_plan_hash: nil)
      expect(later.call).to eq(1)
    end

    it "only logs a power state it can't read once applied" do
      esxi.errors[:power_state] = [ nil, nil, VsphereGuestinfo::Error.new("no session") ]
      change = apply!(approved(plan))
      expect(change.state).to eq("applied")
      expect(lines(change.apply_run)).to include("db-1 was rebuilt, but its power state couldn't be read (no session): look at it in ESXi's host client.")
    end

    it "refuses the console's own instance, applying nothing" do
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      change = apply!(approved(plan))
      expect(change.failure).to eq("db-1 runs the console: the rebuild would power it off mid-apply. Nothing was applied")
      expect(tool_calls("terraform", "apply")).to be_empty
    end
  end

  describe "its approval (owner, 2026-12-21)" do
    before do
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
      InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", services: { "docker" => {}, "postgres" => { "data_volume" => "data" } }, commit_sha: "a" * 40,
                              synced_at: Time.current)
    end

    it "is refused when data on the system disk wasn't confirmed when the change opened" do
      json = plan
      plan_json(json)
      fingerprint = Runs::TerraformPlan.new(json).fingerprint
      id = next_change_id
      change = ChangeRequest.create!(id:, root: "legacy/fleet", title: "Rebuild db-1", state: "waiting_for_approval", plan_hash: fingerprint, head_sha: "b" * 40, base_sha: main_sha,
                                     pr_number: 42, branch: "console/change-1", kind: "rebuild", files: [ { "write" => values.merge("rebuild" => id.to_s) } ],
                                     **ChangeRequest.requested_by(operator))
      expect(change.rebuild_unconfirmed).to eq("Docker data root is on the system disk now, which this rebuild's confirmation didn't cover. Reject this change, then rebuild again.")
      expect(change.approve!(actor: operator, plan_hash: fingerprint)).to be(false)
      change.update!(rebuild_data_lost: [ "Docker data root" ])
      expect(change.rebuild_unconfirmed).to be_nil
      expect(change.approve!(actor: operator, plan_hash: fingerprint)).to be(true)
    end

    it "is refused while the services can't be checked, or the instance is gone" do
      change = ChangeRequest.new(root: "legacy/fleet", kind: "rebuild", files: [ { "write" => values } ], target_path: "tf-config/projects/fleet/instance_db-1.tf")
      StoredCatalog.delete_all
      expect(change.rebuild_unconfirmed).to start_with("db-1's services can't be checked until a plan records the catalog")
      instance.destroy!
      expect(change.rebuild_unconfirmed).to eq("db-1 isn't an instance now. Reject this change.")
      expect(ChangeRequest.new(kind: "resize").rebuild_unconfirmed).to be_nil
    end
  end

  # UBI-REQUEST (review of #632): said since the approval, whatever let it be.
  it "is refused before the merge when the instance is said to run another system than its image's, and waits again" do
    change = approved(plan)
    instance.update!(family: "ubuntu2604", family_by_hand: true)
    apply!(change)
    expect(change).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil, merged_at: nil,
                                      failure: "db-1 is said to run Ubuntu 26.04 LTS, and this rebuild would put Debian 13 on it. Reject this change. Nothing was merged")
    expect(merge).not_to have_been_requested
    instance.update!(family: "debian13")
    expect(change.rebuild_system_refusal).to be_nil
    instance.update!(family: "ubuntu2604")
    change.merge_sha = merge_sha # main has its image: only finishing it is left
    expect(change.rebuild_system_refusal).to be_nil
  end

  # The volumes run is the first contact with the new VM, which trusts its new host key (review of #359).
  it "starts the volumes run for an instance without volumes or services too" do
    values.delete("volumes")
    change = apply!(approved(plan(after: disks.first(1)).tap { _1["resource_changes"][1]["change"]["before"]["disk"] = disks.first(1) }))
    expect(change).to have_attributes(state: "applied", services_plan_hash: nil, host_key_retrust_at: be_present)
    expect(Run.find_by!(job_type: "volumes").parameters).to eq("tenant" => "legacy/fleet", "instance" => "db-1", "change_request" => change.id)
    expect(Run.where(job_type: "service_install")).to be_empty
  end

  it "takes another VM's marker created for the first time, in a root not applied since, for nothing (review of #359)" do
    json = plan(extra: [ resource("module.web.terraform_data.rebuild", "terraform_data", %w[create], nil, { "input" => nil }, module_address: "module.web", name: "rebuild") ])
    expect(apply!(approved(json)).state).to eq("applied")
  end

  it "logs a volumes run it couldn't start, leaving the rebuild applied, and the card offers Retry" do
    allow(Runs).to receive(:mount_volumes!).and_raise(ActiveRecord::ConnectionTimeoutError)
    change = apply!(approved(plan))
    expect(change.state).to eq("applied")
    expect(lines(change.apply_run)).to include("Couldn't start db-1's volumes run after the rebuild (ConnectionTimeoutError); start it with Retry on its Settings tab.")
  end

  it "says when another volumes run was on its way, so the rebuild's own wasn't started, and the card offers Retry" do
    change = approved(plan)
    other = Runs.mount_volumes!(tenant: "legacy/fleet", name: "db-1", actor: operator)
    apply!(change)
    expect(change.state).to eq("applied")
    expect(Run.where(job_type: "volumes").pluck(:id)).to eq([ other.id ])
    expect(lines(change.apply_run)).to include("Another volumes run is already on its way for db-1, so the rebuild's own, which trusts its new SSH host key and installs its services again, " \
                                               "wasn't started: start it with Retry on its Settings tab once that run ends.")
    expect(lines(change.apply_run).grep(/Checking db-1's volumes/)).to be_empty
    expect(RebuildRequest.new(instance:).status).to have_attributes(state: :failed, run: nil)
  end

  # A partial apply (review of #359): the marker applied, then the apply stopped. Plan again finishes it.
  describe "the steps recorded (CHANGE-STEPS)", :records_steps do
    it "are the shutdown and the replacement, then its volumes run, which adds its services'" do
      FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
      fake.join("files/tf-config/projects/fleet/instance_db-1.services.yml").write("docker: {}\n")
      change = apply!(approved(plan))
      expect(steps_of(change)).to eq([ "final_checks done", "shut_down done", "replace_instance done", "check_volumes follows" ])
      volumes = Run.find_by!(job_type: "volumes")
      expect(change.steps.last.run).to eq(volumes)
      Runs::VolumesJob.new.send(:services_next, volumes, RunLog.new(volumes))
      expect(change.steps.reload.last).to have_attributes(name: "install_services", state: "follows", apply_run_id: change.apply_run_id, run: Run.find_by!(job_type: "service_install"))
    end

    it "don't name another volumes run, even a queued one: only its own trusts the new key and installs its services" do
      change = approved(plan)
      Runs.mount_volumes!(tenant: "legacy/fleet", name: "db-1", actor: operator)
      apply!(change)
      expect(change.steps.last).to have_attributes(name: "check_volumes", state: "follows", run: nil, note: "another_going")
    end

    it "say it was off already" do
      esxi.state = "poweredOff"
      expect(steps_of(apply!(approved(plan))).first(3)).to eq([ "final_checks done", "shut_down done was_off", "replace_instance done" ])
    end

    it "are the replacement alone when it finishes an earlier apply" do
      change = approved(finishing)
      change.update_columns(rebuild_identity: recorded)
      esxi.state = nil
      expect(steps_of(apply!(change))).to eq([ "final_checks done", "replace_instance done", "check_volumes follows" ])
    end
  end

  describe "Plan again after a partial apply" do
    it "creates the VM that the apply destroyed, checked against the one it recorded, and marks its new host key" do
      change = approved(finishing)
      change.update_columns(rebuild_identity: recorded)
      esxi.state = nil # gone
      change = apply!(change)
      expect(change).to have_attributes(state: "applied", host_key_retrust_at: be_present, volume_powered_off_at: nil)
      expect(esxi.called).not_to include(:shutdown_guest)
      expect(lines(change.apply_run)).to include("Finishing db-1's rebuild: an earlier apply of it stopped after its marker was applied.")
      expect(Run.find_by!(job_type: "volumes").parameters["change_request"]).to eq(change.id)
    end

    it "updates only the record of a VM replaced already" do
      change = approved(finishing(vm: "new-uuid", create: false))
      change.update_columns(rebuild_identity: recorded)
      expect(apply!(change)).to have_attributes(state: "applied", host_key_retrust_at: be_present)
    end

    it "marks the host key when finishing fails too" do
      answer("apply_fails", "")
      change = approved(finishing)
      change.update_columns(rebuild_identity: recorded)
      esxi.vm_id_now = "new-uuid"
      expect(apply!(change)).to have_attributes(state: "failed", host_key_retrust_at: be_present)
    end

    it "refuses a create unlike the recorded VM, one with nothing recorded, and one that would replace nothing" do
      change = approved(finishing.tap { _1["resource_changes"].first["change"]["after"]["disk"] = disks.first(1) })
      change.update_columns(rebuild_identity: recorded)
      expect(apply!(change).failure).to include("would rebuild db-1 with other disks (volumes/db-1/data.vmdk would be left off)")
      change.update!(state: "rejected")

      change = approved(finishing)
      expect(apply!(change).failure).to include("the instance it replaces wasn't recorded before the apply")
      change.update!(state: "rejected")

      change = approved(finishing(vm: "old-uuid", create: false, record: %w[no-op]))
      change.update_columns(rebuild_identity: recorded)
      expect(apply!(change).failure).to include("db-1 is still the instance it was to replace: the apply stopped before the replace. Rebuild it again from its Settings tab")
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "refuses anything else in the plan, with Plan again" do
      change = approved(finishing.tap { _1["resource_changes"] << resource("module.web.vsphere_virtual_machine.this", "vsphere_virtual_machine", %w[update], {}, {}, module_address: "module.web") })
      change.update_columns(rebuild_identity: recorded)
      expect(apply!(change).failure).to include("a rebuild replaces only db-1's instance, but the plan would also update module.web.vsphere_virtual_machine.this")
    end
  end

  it "refuses a plan that only creates its own marker, with Plan again: main isn't applied since modules/vm took it" do
    json = plan
    json["prior_state"]["values"]["root_module"]["child_modules"].first["resources"].pop
    json["resource_changes"] = [ resource("module.db-1.terraform_data.rebuild", "terraform_data", %w[create], nil, { "input" => "1" }, name: "rebuild") ]
    change = apply!(approved(json))
    expect(change.failure).to include("db-1's rebuild marker isn't in Terraform's state yet, so this plan would replace nothing: put the rest right by hand first, then try again")
    expect(change.plan_again?).to be(true)
  end

  # Data loss is the main risk: a rebuild never deletes or replaces a volume's file, whatever its plan says.
  it "refuses a plan that leaves a volume off the new VM, deletes or replaces a volume's file or changes anything else, applying nothing" do
    {
      plan(after: disks.first(1)) => "would rebuild db-1 with other disks (volumes/db-1/data.vmdk would be left off)",
      plan.tap { _1["resource_changes"][1]["change"]["after"]["network_interface"] = old_card } =>
        "would rebuild db-1 without the static MAC address its file sets (its MAC address wouldn't be static)",
      plan(extra: [ resource("vsphere_virtual_disk.db-1_data", "vsphere_virtual_disk", %w[delete create], { "vmdk_path" => path, "size" => 100 }, { "vmdk_path" => path, "size" => 100 }, module_address: nil) ]) =>
        "The plan would replace volume #{path}, deleting its data: refused.",
      plan(extra: [ resource("vsphere_virtual_disk.db-1_data", "vsphere_virtual_disk", %w[delete], { "vmdk_path" => path, "size" => 100 }, nil, module_address: nil) ]) =>
        "The plan would delete volume #{path}, which this change doesn't ask for: refused.",
      plan(extra: [ resource("module.web.vsphere_virtual_machine.this", "vsphere_virtual_machine", %w[update], { "num_cpus" => 1 }, { "num_cpus" => 2 }, module_address: "module.web") ]) =>
        "a rebuild replaces only db-1's instance, but the plan would also update module.web.vsphere_virtual_machine.this: put the rest right by hand first, then try again",
      # Another VM's marker created for the first time is harmless (review of #359); anything else of it is not.
      plan(extra: [ resource("module.web.terraform_data.rebuild", "terraform_data", %w[create], nil, { "input" => nil }, module_address: "module.web", name: "rebuild"),
                    resource("module.web.vsphere_virtual_machine.this", "vsphere_virtual_machine", %w[update], { "num_cpus" => 1 }, { "num_cpus" => 2 }, module_address: "module.web") ]) =>
        "the plan would also update module.web.vsphere_virtual_machine.this: put"
    }.each do |json, refusal|
      ChangeRequest.where(state: %w[waiting_for_approval applying failed]).update_all(state: "rejected")
      change = apply!(approved(json))
      expect(change).to have_attributes(state: "failed")
      expect(change.failure).to include(refusal)
      expect(tool_calls("terraform", "apply")).to be_empty
    end
  end

  it "refuses a plan that doesn't replace the instance" do
    json = plan
    json["resource_changes"] = json["resource_changes"].reject { _1["type"] == "vsphere_virtual_machine" }
    change = apply!(approved(json))
    expect(change.failure).to include("the plan would update module.db-1, but a rebuild replaces it: nothing was changed")
  end

  it "validates the change's file: written from an image, its marker the change's own id" do
    change = ChangeRequest.new(root: "legacy/fleet", title: "Rebuild db-1", kind: "rebuild", files: [ { "write" => values.merge("rebuild" => "7") } ], **ChangeRequest.requested_by(operator))
    message = "must write the instance's file from an image, its rebuild marker the change's id, for a rebuild"
    expect(change).not_to be_valid
    expect(change.errors[:files]).to include(message)
    change.id = 7
    expect(change).to be_valid
    change.files = [ { "write" => values.except("image_ovf").merge("rebuild" => "7", "disk_label" => "Hard disk 1") } ]
    expect(change).not_to be_valid
    change.files = [ { "write" => values.merge("rebuild" => "7") }, { "delete" => "tf-config/projects/fleet/instance_db-1.services.yml" } ]
    expect(change).not_to be_valid
  end
end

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
  let(:guest) { instance_double(VsphereGuestinfo, power_state: "poweredOn", shutdown_guest: true, power_on: true, tools_running?: true, attached_disk_gb: 100, file_disk_gb: 50) }
  let!(:checks) { stub_ci(ci_passed) }
  let!(:merge) do
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
  end

  before do
    answer("head", merge_sha)
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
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

  def detach = { "address" => "module.db-1.vsphere_virtual_machine.this", "module_address" => "module.db-1", "mode" => "managed", "type" => "vsphere_virtual_machine",
                 "change" => { "actions" => %w[update], "before" => { "disk" => [ { "label" => "disk0", "size" => 60 }, { "label" => "volume-data", "attach" => true, "path" => path, "unit_number" => 1 } ] },
                               "after" => { "disk" => [ { "label" => "disk0", "size" => 60 } ] }, "after_unknown" => { "disk" => [ {} ] } } }

  def approved(kind, files, json, volume: path)
    plan_json(json)
    fingerprint = Runs::TerraformPlan.new(json).fingerprint
    change = ChangeRequest.create!(root: "legacy/fleet", title: "#{kind} data", state: "waiting_for_approval", plan_hash: fingerprint, head_sha: "b" * 40, base_sha: main_sha,
                                   pr_number: 42, branch: "console/change-1", kind:, volume_path: volume, files:, needs_power_off: Runs::TerraformPlan.new(json).power_off?,
                                   **ChangeRequest.requested_by(operator))
    expect(change.approve!(actor: operator, plan_hash: fingerprint, power_off: true)).to be_truthy
    change
  end

  def vm_access! = Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }

  def apply!(change)
    Runs::ApplyJob.perform_now(change.apply_run.id)
    change.reload
  end

  def grow_attached(json = plan(%w[update]))
    approved("volume_grow", [ { "write" => values.merge("volumes" => [ data.merge("size_gb" => 200) ]) } ], json)
  end

  describe "an attached volume's Grow" do
    it "shuts the guest down, applies, powers it on, waits for its boot and confirms the size, then grows the filesystem in a run of its own" do
      change = grow_attached
      expect(change.needs_power_off).to be(true) # the plan shows it; approval confirmed it
      allow(guest).to receive(:power_state).and_return("poweredOn", "poweredOn", "poweredOff")
      allow(guest).to receive(:attached_disk_gb).and_return(100, 200)
      allow(guest).to receive(:tools_running?).and_return(false, true)
      expect(apply!(change).state).to eq("applied")
      expect(guest).to have_received(:shutdown_guest).with("db-1").ordered
      expect(guest).to have_received(:power_on).with("db-1").ordered
      expect(tool_calls("terraform", "apply").size).to eq(1)
      run = change.apply_run
      expect(lines(run)).to include("vSphere has #{path} at 100 GB.", "Shutting db-1's guest down for the grow.", "db-1 is powered off.", "Powered db-1 on.", "db-1 has booted.",
                                    "vSphere has #{path} at 200 GB now.", "Mounting db-1's volumes with Ansible, in a run of its own.")
      expect(Run.find_by!(job_type: "volumes").parameters).to eq("tenant" => "legacy/fleet", "instance" => "db-1")
    end

    it "takes an instance off already as it is" do
      change = grow_attached(plan(%w[update], power: "poweredOff"))
      allow(guest).to receive(:power_state).and_return("poweredOff")
      allow(guest).to receive(:attached_disk_gb).and_return(100, 200)
      expect(apply!(change).state).to eq("applied")
      expect(guest).not_to have_received(:shutdown_guest)
      expect(lines(change.apply_run)).to include("db-1 is off already.")
    end

    it "powers the instance on even when the apply fails, and fails with the apply's reason" do
      change = grow_attached
      allow(guest).to receive(:power_state).and_return("poweredOn", "poweredOff")
      answer("apply_fails", "")
      expect(apply!(change).state).to eq("failed")
      expect(guest).to have_received(:power_on).with("db-1")
      expect(change.failure).to include("terraform")
    end

    it "fails loudly, saying the instance is off, when it can't power it on, whether the apply grew the volume or not" do
      change = grow_attached
      allow(guest).to receive(:power_state).and_return("poweredOn", "poweredOff")
      allow(guest).to receive(:power_on).and_raise(VsphereGuestinfo::Error, "the host's task failed: no")
      expect(apply!(change).failure).to eq("db-1 is powered off: the volume was grown, but powering it on failed (the host's task failed: no). Power it on in ESXi's host client now")
      change.update_columns(state: "applying", failure: nil, merge_sha: nil)
      change.apply_run.update_columns(state: "queued")
      allow(guest).to receive(:power_state).and_return("poweredOn", "poweredOff")
      answer("apply_fails", "")
      expect(apply!(change).failure).to start_with("db-1 is powered off: the apply failed (")
      allow(guest).to receive(:power_on).and_return(false)
      change.update_columns(state: "applying", failure: nil, merge_sha: nil)
      change.apply_run.update_columns(state: "queued")
      expect(apply!(change).failure).to include("db-1 is powered off", "(no VM called db-1)")
    end

    it "applies nothing when the guest won't shut down, can't be asked to, isn't on, or vSphere has no such VM" do
      stub_const("Runs::VolumeSequence::SHUTDOWN_WAIT", 0.seconds)
      change = grow_attached
      expect(apply!(change).failure).to eq("db-1 didn't shut down within 0 seconds: nothing was applied. Look at it in ESXi's host client")
      expect(tool_calls("terraform", "apply")).to be_empty
      retry_apply = lambda do
        change.update_columns(state: "applying", failure: nil, merge_sha: nil)
        change.apply_run.update_columns(state: "queued")
        apply!(change).failure
      end
      allow(guest).to receive(:shutdown_guest).and_raise(VsphereGuestinfo::Error, "the host answered HTTP 500: tools not running")
      expect(retry_apply.()).to eq("couldn't shut db-1 down (the host answered HTTP 500: tools not running): nothing was applied")
      allow(guest).to receive(:power_state).and_return("suspended")
      expect(retry_apply.()).to eq("db-1 is suspended: power it on or off first. Nothing was applied")
      allow(guest).to receive(:power_state).and_return(nil)
      expect(retry_apply.()).to eq("vSphere has no VM called db-1: nothing was applied")
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "fails when the guest doesn't boot, or its boot can't be read, saying it was powered on" do
      stub_const("Runs::VolumeSequence::BOOT_WAIT", 0.seconds)
      change = grow_attached
      allow(guest).to receive(:power_state).and_return("poweredOn", "poweredOff")
      allow(guest).to receive(:tools_running?).and_return(false)
      expect(apply!(change).failure).to eq("db-1 was powered on, but its guest tools didn't start within 0 seconds: look at its console in ESXi's host client")
      change.update_columns(state: "applying", failure: nil, merge_sha: nil)
      change.apply_run.update_columns(state: "queued")
      allow(guest).to receive(:power_state).and_return("poweredOn", "poweredOff")
      allow(guest).to receive(:tools_running?).and_raise(Integrations::Http::Unreachable, "timed out")
      expect(apply!(change).failure).to eq("db-1 was powered on, but its boot couldn't be read (timed out)")
    end

    it "refuses a size no more than vSphere's before anything is done, and fails when vSphere's size after isn't the one asked" do
      change = grow_attached
      allow(guest).to receive(:attached_disk_gb).and_return(200)
      expect(apply!(change).failure).to eq("vSphere has #{path} at 200 GB already: grow it beyond 200 GB. Nothing was changed")
      expect(guest).not_to have_received(:shutdown_guest)
      change.update_columns(state: "applying", failure: nil, merge_sha: nil)
      change.apply_run.update_columns(state: "queued")
      allow(guest).to receive(:power_state).and_return("poweredOn", "poweredOff")
      allow(guest).to receive(:attached_disk_gb).and_return(100, 100)
      expect(apply!(change).failure).to eq("vSphere has #{path} at 100 GB after the apply, not 200 GB: Terraform's state may record a size the disk hasn't. Grow it again beyond 200 GB")
      change.update_columns(state: "applying", failure: nil, merge_sha: nil)
      change.apply_run.update_columns(state: "queued")
      allow(guest).to receive(:attached_disk_gb).and_return(nil)
      expect(apply!(change).failure).to eq("vSphere has no disk at #{path}: nothing was changed")
      allow(guest).to receive(:attached_disk_gb).and_raise(VsphereGuestinfo::Error, "the host answered HTTP 500")
      change.update_columns(state: "applying", failure: nil, merge_sha: nil)
      change.apply_run.update_columns(state: "queued")
      expect(apply!(change).failure).to eq("couldn't read #{path}'s size from vSphere (the host answered HTTP 500): nothing was changed")
    end
  end

  it "grows an unattached volume with no downtime, its size read from the datastore before and after" do
    unattached = "volumes/web-old/data.vmdk"
    files = [ { "volumes" => { "name" => "web-old", "volumes" => [ { "name" => "data", "size_gb" => 80, "path" => unattached } ] } } ]
    change = approved("volume_grow", files, plan(%w[update], before: 50, after: 80, attached: false, file_path: unattached), volume: unattached)
    allow(guest).to receive(:file_disk_gb).and_return(50, 80)
    expect(apply!(change).state).to eq("applied")
    expect(guest).not_to have_received(:shutdown_guest)
    expect(guest).not_to have_received(:power_on)
    expect(guest).to have_received(:file_disk_gb).with(unattached).twice
    expect(Run.where(job_type: "volumes")).to be_empty
  end

  describe "an attached volume's Delete" do
    let(:ansible) { instance_double(Runs::VolumeAnsible) }

    before do
      vm_access!
      allow(Runs::VolumeAnsible).to receive(:new).and_return(ansible)
    end

    def deleting = approved("volume_delete", [ { "write" => values.merge("volumes" => []) } ], plan(%w[delete], extra: [ detach ]))

    it "unmounts it first, then applies the one deletion and the detach" do
      allow(ansible).to receive(:unmount).and_return(Runs::AnsibleWork::Recap.new(ok: 3, changed: 2, unreachable: 0, failed: 0))
      change = deleting
      expect(apply!(change).state).to eq("applied")
      expect(ansible).to have_received(:unmount).with(anything, anything, "legacy/fleet", "db-1", "data")
      expect(Runs::VolumeAnsible).to have_received(:new).with(run: change.apply_run, credentials: hash_including("vm_access"), ssh_user: "engineer")
      expect(lines(change.apply_run)).to include("Unmounted data on db-1 and dropped its fstab line.")
      expect(tool_calls("terraform", "apply").size).to eq(1)
      expect(Run.where(job_type: "volumes")).to be_empty
    end

    it "applies nothing when the unmount fails or prints no recap, or Instance access isn't set up" do
      allow(ansible).to receive(:unmount).and_return(Runs::AnsibleWork::Recap.new(ok: 1, changed: 0, unreachable: 0, failed: 1, status: 2))
      change = deleting
      expect(apply!(change).failure).to eq("couldn't unmount data on db-1: 0 unreachable, 1 failed: nothing was applied. Read the log, then Plan again")
      allow(ansible).to receive(:unmount).and_return(nil)
      change.update_columns(state: "applying", failure: nil, merge_sha: nil)
      change.apply_run.update_columns(state: "queued")
      expect(apply!(change).failure).to eq("couldn't unmount data on db-1: nothing was applied. Read the log, then Plan again")
      expect(tool_calls("terraform", "apply")).to be_empty
      access = Integration.for("vm_access")
      allow(Integration).to receive(:for).and_call_original
      allow(Integration).to receive(:for).with("vm_access").and_return(access)
      allow(access).to receive(:credential).and_raise(CredentialBox::Unreadable)
      change.update_columns(state: "applying", failure: nil, merge_sha: nil)
      change.apply_run.update_columns(state: "queued")
      expect(apply!(change).failure).to eq("a saved credential can't be opened by this worker: test the integrations in Settings")
      access.destroy!
      allow(Integration).to receive(:for).with("vm_access").and_call_original
      change.update_columns(state: "applying", failure: nil, merge_sha: nil)
      change.apply_run.update_columns(state: "queued")
      expect(apply!(change).failure).to eq("Instance access is not set up in Settings, Integrations: a volume's Delete unmounts it first")
    end
  end

  it "deletes an unattached volume with no unmount" do
    unattached = "volumes/web-old/data.vmdk"
    change = approved("volume_delete", [ { "volumes" => { "name" => "web-old", "volumes" => [] } } ], plan(%w[delete], attached: false, file_path: unattached), volume: unattached)
    expect(apply!(change).state).to eq("applied")
    expect(tool_calls("terraform", "apply").size).to eq(1)
  end

  describe "the plan check" do
    it "refuses a Grow whose plan leaves the disk alone, or changes anything else, and a Delete that deletes anything else" do
      leaves = plan(%w[update])
      leaves["resource_changes"] = []
      change = grow_attached(leaves)
      expect(apply!(change).failure).to eq("the plan leaves #{path} alone: Terraform's state already records 200 GB, though vSphere may not have it (a grow that failed). " \
                                           "Grow it beyond 200 GB instead; nothing was changed")
      other = { "address" => "module.lb.cloudflare_record.this[0]", "module_address" => "module.lb", "mode" => "managed", "type" => "cloudflare_record", "change" => { "actions" => %w[update] } }
      ChangeRequest.update_all(state: "rejected")
      change = grow_attached(plan(%w[update], after: 300, extra: [ other ]))
      expect(apply!(change).failure).to eq("a volume's Grow changes only #{path}, but the plan would update vsphere_virtual_disk.db-1_data and update module.lb.cloudflare_record.this[0]: " \
                                           "apply main first, then Plan again; nothing was changed")
      ChangeRequest.update_all(state: "rejected")
      change = approved("volume_delete", [ { "write" => values.merge("volumes" => []) } ], plan(%w[delete], extra: [ other ]))
      vm_access!
      expect(apply!(change).failure).to eq("a volume's Delete changes only #{path}, but the plan would update module.lb.cloudflare_record.this[0]: apply main first, then Plan again; nothing was changed")
    end

    it "refuses an attached volume's grow while its instance runs in any other change's plan" do
      resize = ChangeRequest.create!(root: "legacy/fleet", title: "Resize", state: "waiting_for_approval", plan_hash: "x", head_sha: "b" * 40, base_sha: main_sha, pr_number: 42,
                                     branch: "console/change-1", kind: "resize", files: [ { "write" => values } ], **ChangeRequest.requested_by(operator))
      job = Runs::ApplyJob.new
      expect { job.send(:refuse_disk_changes!, Runs::TerraformPlan.new(plan(%w[update])), resize) }.to raise_error(Runs::Failure, /isn't powered off/)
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

    it "writes an unattached volume's grow and delete from main's volumes file, after reading its size from vSphere" do
      plan_json(plan(%w[update], before: 50, after: 80, attached: false, file_path: "volumes/web-old/data.vmdk"))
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

    it "refuses a grow to no more than vSphere's size before pushing" do
      allow(guest).to receive(:file_disk_gb).and_return(90)
      grown = propose("volume_grow", [ { "volumes" => { "name" => "web-old", "volumes" => [ { "name" => "data", "size_gb" => 80, "path" => "volumes/web-old/data.vmdk" } ] } } ], "volumes/web-old/data.vmdk")
      expect(grown.failure).to eq("vSphere has volumes/web-old/data.vmdk at 90 GB already: grow it beyond 90 GB. Nothing was changed")
      expect(tool_calls("git", "push")).to be_empty
    end
  end
end

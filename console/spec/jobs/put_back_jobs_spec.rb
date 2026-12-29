require "rails_helper"

# Put it back on the worker (APPLY-MAIN, FR-1.2, FR-S.2): main as it is, planned for the whole tenant, approved and applied with no
# pull request; and what such a plan is refused.
RSpec.describe "Put it back's runs" do
  include_context "terraform stand-ins"

  let(:vm) { "module.db-1.vsphere_virtual_machine.this" }
  let(:change) { put_back! }

  before do
    new_tenant!("shop", posture: "public", interface_identifier: "opt9", root_written: true)
    fake.join("files/tf-config/tenants/shop").mkpath
    %w[db-1 web-1].each { |name| Instance.create!(tenant: "shop", name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on") }
    plan!(resized)
  end

  def put_back!(name = "db-1")
    ChangeRequest.propose!(root: "shop", kind: "put_back", title: "Put #{name || 'shop'} back as it should be", files: [ { "put_back" => { "name" => name } } ], actor: operator)
  end

  # A plan of main: held is what state has and nothing changes.
  def plan!(*changes, held: {}, drift: nil, **)
    json = plan_of(*changes, held:, **).instance_variable_get(:@plan)
    # What the plan puts back was changed outside: as refresh found it, from what state had.
    json["resource_drift"] = drift || changes.select { _1.dig("change", "actions") == %w[update] }.map { |c| c.merge("change" => { "actions" => %w[update], "before" => c["change"]["after"], "after" => c["change"]["before"] }) }
    plan_json(json)
  end

  # db-1 as somebody made it, and as main has it.
  def resized(name = "db-1", power: "on") = planned("module.#{name}.vsphere_virtual_machine.this", "update", before: old_vm(name, cpus: 6, memory: 16_384, power:), after: old_vm(name, cpus: 4, memory: 8192, power:))

  def propose!(of = change)
    run = Run.where(job_type: "propose").last
    Runs::ProposeJob.perform_now(run.id)
    of.reload
  end

  def apply!(power_off: true)
    raise "not approved" unless change.approve!(actor: operator, plan_hash: change.plan_hash, power_off:)

    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  it "plans main as it is, says each difference and what restarts, and applies it once approved, with no branch and no pull request", :records_steps do
    expect(propose!).to have_attributes(state: "waiting_for_approval", pr_number: nil, head_sha: main_sha, base_sha: nil, needs_power_off: true, target_path: "put_back/shop", roots: [ "shop" ])
    expect(change.plan_facts).to include("rows" => [ { "label" => "db-1's vCPU", "was" => "6", "value" => "4" }, { "label" => "db-1's memory", "was" => "16 GB", "value" => "8 GB" } ],
                                         "effects" => [ { "level" => "warn", "text" => "db-1 restarts" } ], "also" => [], "complete" => true, "power_off" => [ "db-1" ])
    expect(tool_calls("git").map { _1["args"].first }.uniq).to eq(%w[clone rev-parse])
    expect(lines(change.plan_run)).to include(end_with("Main as it is waits for approval."))
    expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(false) # its restart isn't confirmed
    expect(apply!).to have_attributes(state: "applied", merge_sha: nil)
    expect(tool_calls("terraform", "apply").size).to eq(1)
    expect(change.steps.pluck(:name, :state)).to eq([ %w[final_checks done], %w[put_back done] ])
    expect(Run.where(job_type: "plan", root: "shop").count).to eq(1) # the instances are read again
    expect(Run.where(job_type: %w[volumes size_check system_disk service_install])).to be_empty
  end

  it "covers the whole tenant: every instance, a DNS record that is gone, and a setting no rule has words for" do
    gone = record("web-1", proxied: false)
    plan!(resized, resized("web-1"), planned("module.web-1.cloudflare_record.this[0]", "create", after: gone),
          planned("vsphere_virtual_disk.old_logs", "update", before: volume_file("volumes/old/logs.vmdk", 10), after: volume_file("volumes/old/logs.vmdk", 20)),
          drift: [ planned("module.web-1.cloudflare_record.this[0]", "delete", before: gone), *[ "db-1", "web-1" ].map { |name| resized(name).tap { _1["change"].merge!("before" => _1["change"]["after"], "after" => _1["change"]["before"]) } } ])
    facts = propose!.plan_facts
    expect(facts["rows"].map { _1["label"] }).to eq([ "db-1's vCPU", "db-1's memory", "web-1's vCPU", "web-1's memory", "Address" ])
    expect(facts["also"].map { _1.slice("address", "action", "own") }).to eq([ { "address" => "vsphere_virtual_disk.old_logs", "action" => "updated in place", "own" => true },
                                                                              { "address" => "module.web-1.cloudflare_record.this[0]", "action" => "was deleted outside Terraform", "own" => true } ])
    expect(facts["power_off"]).to match_array(%w[db-1 web-1])
    # The volume's size wasn't changed outside: main has it, and it was never applied.
    expect(facts["effects"].map { _1["text"] }).to include("vsphere_virtual_disk.old_logs has changes on main that were never applied, and gets them too")
  end

  # DNS-TTL: a record's time to live is no difference on any page, so tenants:apply_main asks for it.
  it "says how long each record is remembered for, when main has another time, and lists a time no rule has words for" do
    dns = ->(name, was) { planned("module.#{name}.cloudflare_record.this[0]", "update", before: record(name, ttl: was), after: record(name)) }
    plan!(dns.("db-1", 3600), dns.("web-1", 60), drift: [])
    facts = propose!.plan_facts
    expect(facts["rows"]).to eq([ { "label" => "db-1.example.net's DNS record is remembered for", "was" => "1 hour", "value" => "5 minutes" } ])
    expect(facts["also"].sole).to include("address" => "module.web-1.cloudflare_record.this[0]", "changes" => [ { "name" => "ttl", "was" => "60", "value" => "300" } ])
    expect(facts["power_off"]).to eq([])
    plan!(planned("module.db-1.cloudflare_record.this[0]", "update", before: record("db-1"), after: record("db-1", ttl: 3600)), drift: []) # the way back
    change.update!(state: "failed")
    expect(propose!(put_back!(nil)).plan_facts["rows"].sole).to include("was" => "5 minutes", "value" => "1 hour")
  end

  it "says what main has for an instance that was never applied, beside what was changed outside" do
    ahead = resized
    ahead["change"]["before"]["num_cpus"] = 2 # nobody changed the vCPU: main asks for more than was ever applied
    drift = planned(vm, "update", before: old_vm("db-1", cpus: 2, memory: 8192), after: old_vm("db-1", cpus: 2, memory: 16_384))
    plan!(ahead, drift: [ drift ])
    expect(propose!.plan_facts["effects"].map { _1["text"] }).to include("db-1 has changes on main that were never applied, and gets them too")
  end

  it "refuses to delete, replace, forget or make an instance or a disk, whoever's it is" do
    disk = volume_file("volumes/db-1/data.vmdk", 100)
    {
      planned(vm, "delete", before: old_vm("db-1")) => "would delete #{vm}",
      planned(vm, %w[delete create], before: old_vm("db-1"), after: old_vm("db-1")) => "would replace db-1, deleting its disks",
      planned(vm, "create", after: old_vm("db-1")) => "would create #{vm}",
      planned("vsphere_virtual_disk.db-1_data", "create", after: disk) => "would create vsphere_virtual_disk.db-1_data",
      planned("vsphere_virtual_disk.db-1_data", "delete", before: disk) => "would delete volume volumes/db-1/data.vmdk",
      planned("module.db-1.cloudflare_record.this[0]", "delete", before: record("db-1")) => "would delete module.db-1.cloudflare_record.this[0]",
      planned("module.db-1.cloudflare_record.this[0]", "forget", before: record("db-1")) => "would forget module.db-1.cloudflare_record.this[0]"
    }.each do |what, words|
      plan!(what)
      refused = propose!(put_back!)
      expect(refused).to have_attributes(state: "failed", plan_again?: false)
      expect(refused.failure).to include(words), "#{words}: #{refused.failure}"
    end
    expect(tool_calls("terraform", "apply")).to be_empty
  end

  it "refuses a protected instance's removal, the console's own power-off and a smaller disk, as every change does" do
    Instance.find_by!(name: "db-1").update!(protected: true)
    plan!(planned(vm, "delete", before: old_vm("db-1")))
    expect(propose!(put_back!).failure).to include("would destroy db-1, which is protected")
    allow(MoveRequest).to receive(:console_named?).and_return(true)
    plan!(resized)
    expect(propose!(put_back!).failure).to include("would power off db-1, which runs this console")
    allow(MoveRequest).to receive(:console_named?).and_call_original
    plan!(planned(vm, "update", before: old_vm("db-1", disk: 60), after: old_vm("db-1", disk: 40)))
    expect(propose!(put_back!)).to have_attributes(state: "failed", failure: include("db-1"))
  end

  # The provider starts an instance that isn't on once it has changed it (#589: one may be off on purpose). The worker stops it
  # again (INSTANCE-POWER).
  it "puts back an instance that is off, says that it is turned on for this, and stops each again" do
    Instance.update_all(power_state: "off")
    plan!(resized(power: "off"), resized("web-1", power: "off"))
    expect(propose!.plan_facts["effects"].map { _1["text"] }).to eq([ "db-1 is off. It is turned on for this, then off again", "web-1 is off. It is turned on for this, then off again" ])
    expect(apply!.state).to eq("applied")
    expect(Run.where(job_type: "power").order(:id).map(&:parameters)).to eq(%w[db-1 web-1].map { { "tenant" => "shop", "instance" => _1, "turn" => "off", "change_request" => change.id } })
    expect(lines(change.apply_run)).to include("db-1 was off before this: it is stopped again, in a run of its own.")
  end

  it "never wakes an instance that is suspended, when it is planned and again after the approval" do
    plan!(resized(power: "suspended"), resized("web-1", power: "off"))
    expect(propose!(put_back!).failure).to eq("db-1 is suspended, and this would turn it on: power it on in ESXi first, then put it back. Nothing was changed")
    plan!(resized(power: "suspended"), resized("web-1", power: "suspended"))
    expect(propose!(put_back!).failure).to start_with("db-1 and web-1 are suspended, and this would turn them on: power them on in ESXi first")
    # Its DNS record alone doesn't touch the VM.
    plan!(planned("module.db-1.cloudflare_record.this[0]", "update", before: record("db-1", content: "192.0.2.99"), after: record("db-1")), held: { vm => old_vm("db-1", power: "suspended") })
    expect(propose!(put_back!).state).to eq("waiting_for_approval")
    ChangeRequest.last.reject!(actor: operator)

    plan!(resized)
    change
    propose!
    plan!(resized(power: "suspended"))
    expect(apply!).to have_attributes(state: "failed", failure: start_with("db-1 is suspended"), touched_at: nil)
    expect(tool_calls("terraform", "apply")).to be_empty
  end

  it "ends when there is nothing to put back, and has the instances read again" do
    plan!(planned(vm, "no-op", before: old_vm("db-1"), after: old_vm("db-1")))
    expect(propose!).to have_attributes(state: "failed", failure: "there is nothing to put back: shop is as it should be", plan_again?: false)
    expect(Run.where(job_type: "plan", root: "shop").count).to eq(1)
  end

  it "is done, applying nothing, when somebody put it back after the approval", :records_steps do
    propose!
    plan!(planned(vm, "no-op", before: old_vm("db-1"), after: old_vm("db-1")))
    expect(apply!.state).to eq("applied")
    expect(tool_calls("terraform", "apply")).to be_empty
    expect(lines(change.apply_run)).to include("Nothing is left to put back: shop is as it should be.")
    expect(change.steps.pluck(:state).uniq).to eq([ "done" ])
  end

  it "asks again when something else differs by then, and goes on when only main moved" do
    propose!
    plan!(resized, resized("web-1"))
    expect(apply!.state).to eq("waiting_for_approval")
    expect(change.plan_facts["power_off"]).to match_array(%w[db-1 web-1])
    answer("head", "d" * 40)
    expect(apply!.state).to eq("applied")
  end

  it "waits again, applying nothing, when another change was merged and not applied since" do
    propose!
    change.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true)
    other = ChangeRequest.create!(root: "shop", kind: "resize", title: "Resize web-1", state: "failed", merge_sha: "c" * 40, merged_at: 1.minute.ago, **ChangeRequest.requested_by(operator),
                                  files: [ { "write" => { "name" => "web-1", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0" } } ])
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", failure: "Change ##{other.id} (Resize web-1) is merged and isn't applied: finish it first. Nothing was done")
    expect(tool_calls("terraform", "apply")).to be_empty
    expect(change.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true)).to be(false)
    change.reject!(actor: operator)
    expect(propose!(put_back!).failure).to eq("Change ##{other.id} (Resize web-1) is merged and isn't applied: finish it first. Nothing was planned")
  end

  it "that stopped partway is tried again or rejected, and gives way to a new one" do
    propose!
    answer("apply_fails", "")
    expect(apply!).to have_attributes(state: "failed", plan_again?: true, unfinished_put_back?: true)
    expect(ChangeRequest.plan_again).to eq([ change ])
    fake.join("apply_fails").delete
    expect(change.plan_again!(actor: operator)).to be(true)
    plan!(planned(vm, "no-op", before: old_vm("db-1"), after: old_vm("db-1")))
    expect(propose!.state).to eq("applied") # all of it was done after all

    change.update_columns(state: "failed")
    later = put_back!(nil)
    expect(change.reload).to have_attributes(state: "superseded", superseded_by: later)
    later.update_columns(state: "failed", touched_at: Time.current)
    expect(later.reload.reject!(actor: operator)).to be(true)
  end

  # What refuses a change because the plan does more: the root it names is put back first.
  it "is what a stopped volume's Grow waits for" do
    path = "volumes/db-1/data.vmdk"
    values = { "name" => "old", "volumes" => [ { "name" => "data", "size_gb" => 200, "path" => path } ] }
    grow = ChangeRequest.new(root: "shop", kind: "volume_grow", volume_path: path, files: [ { "volumes" => values } ], state: "proposing")
    plan = plan_of(resized, planned("vsphere_virtual_disk.old_data", "update", before: volume_file(path, 100), after: volume_file(path, 200)))
    expect { Runs::ProposeJob.new.send(:refuse_volume_plan!, plan, grow) }
      .to raise_error(Runs::Failure, /but the plan would update #{Regexp.escape(vm)}: put shop back as it should be first, then try again/) { expect(_1.put_back).to eq("shop") }
    grow.merge_sha = "c" * 40 # main has it too now, and only this change knows how to do it
    expect { Runs::ProposeJob.new.send(:refuse_volume_plan!, plan, grow) }.to raise_error(Runs::Failure, /put the rest right by hand first/) { expect(_1.put_back).to be_nil }
  end

  it "names one instance at most, and no file" do
    [ {}, { "name" => "../x" }, { "name" => "db-1", "more" => 1 } ].each do |values|
      made = ChangeRequest.new(root: "shop", kind: "put_back", title: "Put it back", files: [ { "put_back" => values } ], **ChangeRequest.requested_by(operator))
      expect(made).not_to be_valid
      expect(made.errors[:files]).to include("must only say which instance it was asked for on, for a put_back")
    end
  end

  it "takes its turn after a restart or a data move on any instance of the tenant" do
    propose!
    restart = Run.create!(job_type: "services_restart", root: "shop", parameters: { "tenant" => "shop", "instance" => "web-1" }, state: "running", **Run.starter_columns(operator))
    expect(DockerRequest.at_work(change)).to eq(restart)
    expect(DockerRequest.about?(change, Instance.find_by!(name: "web-1"))).to be(true)
    expect(DataMoveHold.at_work(change)).to be_nil
    move = ChangeRequest.new(apply_run_id: 7)
    allow(move).to receive_messages(data_move: { "turn" => 7 }, apply_run: Run.new(state: "running"), root: "shop", instance_name: "web-1", moves_data?: true)
    allow(DataMoveHold).to receive(:applying) { |_, name| move if name == "web-1" }
    expect(DataMoveHold.at_work(change)).to eq(move)
    allow(RebootBoard).to receive(:new).and_return(instance_double(RebootBoard, change_on: change))
    expect(DataMoveHold.at_work(move)).to eq(change)
  end
end

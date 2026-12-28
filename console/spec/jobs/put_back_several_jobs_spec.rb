require "rails_helper"

# Several tenants put back under one approval, on the worker (PutBackSeveralRequest, Runs::SeveralPlans): each is planned and checked by
# itself, and one that can't be is left out with the reason.
RSpec.describe "Putting several tenants back" do
  include_context "terraform stand-ins"

  let(:change) { PutBackSeveralRequest.new(tenants: Tenant.current.where(key: names).order(:key).to_a).submit!(actor: operator) }
  let(:names) { %w[ci lab shop] }

  before do
    names.each do |name|
      new_tenant!(name, posture: "public", interface_identifier: "opt#{names.index(name) + 6}", root_written: true)
      Instance.create!(tenant: name, name: "#{name}-1", address: "module.#{name}-1", in_git: true, in_state: true, power_state: "on")
      fake.join("files/tf-config/tenants/#{name}").mkpath
      plans!(name, longer(name))
    end
    # Each root has a plan of its own, which its apply empties.
    fake.join("terraform").write(fake.join("terraform").read.sub(/^case /, <<~SH + "case "))
      root=$(basename "$PWD")
      if [ "$1" = plan ] && [ -f "#{fake}/broken_$root" ]; then cat "#{fake}/broken_$root" >&2; exit 1; fi
      if [ "$1" = show ]; then cat "#{fake}/plan_$root.json"; exit; fi
      if [ "$1" = apply ]; then [ -f "#{fake}/stuck_$root" ] && exit 1; cp "#{fake}/nothing.json" "#{fake}/plan_$root.json"; exit; fi
    SH
    answer("nothing.json", json_of.to_json)
  end

  def json_of(*changes, **) = plan_of(*changes, **).instance_variable_get(:@plan)

  def plans!(name, *changes, **) = answer("plan_#{name}.json", json_of(*changes, **).to_json)

  def longer(name, was: 3600) = planned("module.#{name}-1.cloudflare_record.this[0]", "update", before: record("#{name}-1", ttl: was), after: record("#{name}-1"))

  def bigger(name) = planned("module.#{name}-1.vsphere_virtual_machine.this", "update", before: old_vm("#{name}-1", cpus: 6), after: old_vm("#{name}-1", cpus: 4))

  def propose!
    Runs::ProposeJob.perform_now((change && Run.where(job_type: "propose").last).id)
    change.reload
  end

  def apply!(power_off: true)
    raise "not approved" unless change.approve!(actor: operator, plan_hash: change.plan_hash, power_off:)

    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  def applied = tool_calls("terraform", "apply").map { File.basename(_1["dir"]) }

  it "asks once for all of them, with each one's differences by tenant, and applies each", :records_steps do
    plans!("lab", longer("lab"), bigger("lab"))
    expect(propose!).to have_attributes(state: "waiting_for_approval", roots: names, title: "Put 3 tenants back as they should be", needs_power_off: true, pr_number: nil, put_back_left_out: {})
    facts = change.plan_facts
    expect(facts["rows"].map { _1.values_at("tenant", "dns_time", "label", "was", "value") }).to eq([
      [ "ci", "ci-1.example.net", "ci-1.example.net's DNS record is remembered for", "1 hour", "5 minutes" ], [ "lab", "lab-1.example.net", "lab-1.example.net's DNS record is remembered for", "1 hour", "5 minutes" ],
      [ "lab", nil, "lab-1's vCPU", "6", "4" ], [ "shop", "shop-1.example.net", "shop-1.example.net's DNS record is remembered for", "1 hour", "5 minutes" ]
    ])
    expect(facts["effects"].map { _1["text"] }).to eq([ "lab-1 has changes on main that were never applied, and gets them too", "lab-1 restarts" ])
    expect(facts).to include("complete" => true, "power_off" => [ "lab-1" ])
    expect(apply!.state).to eq("applied")
    expect(applied).to eq(names)
    expect(change.steps.pluck(:name, :subject, :state)).to eq([ [ "final_checks", nil, "done" ], *names.map { [ "put_back", _1, "done" ] } ])
    expect(Run.where(job_type: "plan").pluck(:root)).to match_array(names) # each is read again
  end

  it "leaves out one that can't be planned, is held, waits for another change or would lose something, and says why" do
    names.push("dev", "old").last(2).each { |name| new_tenant!(name, posture: "public", root_written: true); fake.join("files/tf-config/tenants/#{name}").mkpath; plans!(name, longer(name)) }
    change
    answer("broken_ci", "Error: Failed to query available provider packages\nCould not retrieve the list of available versions for provider hashicorp/vsphere: could not connect to registry.terraform.io: Client.Timeout exceeded while awaiting headers\n")
    RootHold.create!(change_request: change, root: "tf-config/tenants/dev", held_at: Time.current)
    values = { "name" => "old-1", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0" }
    other = ChangeRequest.create!(root: "old", kind: "resize", title: "Resize old-1", state: "failed", merge_sha: "c" * 40, merged_at: 1.minute.ago, files: [ { "write" => values } ], **ChangeRequest.requested_by(operator))
    plans!("lab", planned("module.lab-1.cloudflare_record.this[0]", "delete", before: record("lab-1")))
    expect(propose!).to have_attributes(state: "waiting_for_approval", roots: [ "shop" ])
    expect(change.put_back_left_out).to match("ci" => "The console can't reach registry.terraform.io.", "dev" => /\ATenant dev is held by /, "old" => "Change ##{other.id} (Resize old-1) is merged and isn't applied: finish it first.",
                                              "lab" => "Putting lab back only changes what is there, but the plan would delete module.lab-1.cloudflare_record.this[0].")
    expect(ChangeTitle.new(change).now).to eq("Put shop back as it should be")
    expect(lines(change.plan_run)).to include("Left out ci: The console can't reach registry.terraform.io.")
    expect(change.plan_facts["rows"].sole).to include("tenant" => "shop")
    expect(change.put_back_refusal).to be_nil
    expect(apply!.state).to eq("applied")
    expect(applied).to eq([ "shop" ])
    expect(names.select { ChangeRequest.putting_back(_1).exists? }).to eq([ "shop" ])
  end

  # An apply of a resize of shop-1, whose change is approved.
  def resizing!(state:)
    values = { "name" => "shop-1", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0" }
    resize = ChangeRequest.create!(root: "shop", kind: "resize", title: "Resize shop-1", state: "applying", pr_number: 7, branch: "console/resize-shop-1", head_sha: "b" * 40, approved_head_sha: "b" * 40,
                                   approved_plan_hash: "c" * 64, approved_at: Time.current, files: [ { "write" => values } ], **ChangeRequest.requested_by(operator))
    run = Run.create!(job_type: "apply", root: "shop", state:, queued_job_id: SecureRandom.uuid, parameters: { "root" => "shop", "change_request" => resize.id }, heartbeat_at: Time.current, **Run.starter_columns(operator))
    resize.update!(apply_run: run)
    run
  end

  it "waits for an earlier apply in any of its tenants, a left out one's too, then goes on" do
    answer("broken_shop", "\n")
    propose!
    fake.join("broken_shop").delete
    plans!("shop")
    earlier = resizing!(state: "running")
    expect(apply!.state).to eq("applying")
    expect(change.apply_run).to have_attributes(parked?: true, summary: "Waiting for #{earlier.title}, started earlier, to end first.")
    expect(applied).to be_empty
    earlier.update_columns(state: "succeeded")
    travel_to(change.apply_run.parked_until) { Runs::ApplyJob.perform_now(change.apply_run_id) }
    expect(change.reload.state).to eq("applied")
    expect(applied).to eq(%w[ci lab])
  end

  it "waits for PostgreSQL's data to move on an instance of another of its tenants, which it would power off, and is waited for" do
    plans!("lab", longer("lab"), bigger("lab"))
    propose!
    move = ChangeRequest.new(root: "lab", kind: "services", title: "Move lab-1's data", state: "applying", approved_plan_hash: "c" * 64, target_path: Generated::ServicesFile.path_for("lab", "lab-1"),
                             files: [ { "services" => { "name" => "lab-1", "content" => "", "move" => { "service" => "postgres", "from" => "data", "to" => "logs" } } } ], **ChangeRequest.requested_by(operator))
    move.save!(validate: false)
    run = Run.create!(job_type: "service_apply", root: "lab", state: "running", parameters: { "tenant" => "lab", "change_request" => move.id }, heartbeat_at: Time.current, **Run.starter_columns(operator))
    move.update_columns(apply_run_id: run.id)
    move.note_data_move!(turn: run.id)
    expect(apply!.state).to eq("applying")
    expect(change.apply_run.ci_wait).to include("state" => "runs", "said" => "Waiting for change ##{move.id} on lab-1 to end first.")
    expect(applied).to be_empty
    run.update_columns(state: "succeeded")
    change.apply_run.update_columns(turn_roots: names)
    expect(DataMoveHold.at_work(move)).to eq(change)
    move.update_columns(state: "applied")
    travel_to(change.apply_run.parked_until) { Runs::ApplyJob.perform_now(change.apply_run_id) }
    expect(change.reload.state).to eq("applied")
  end

  it "is waited for by a later apply in any of its tenants, which merges nothing meanwhile" do
    propose!
    change.approve!(actor: operator, plan_hash: change.plan_hash)
    change.reload.apply_run.update_columns(state: "running", heartbeat_at: Time.current)
    later = resizing!(state: "queued")
    Runs::ApplyJob.perform_now(later.id)
    expect(later.reload).to have_attributes(parked?: true, summary: "Waiting for #{change.apply_run.title}, started earlier, to end first.")
    expect(ChangeRequest.find(later.parameters["change_request"])).to have_attributes(state: "applying", merge_sha: nil)
  end

  it "ends, leaving nobody out, when the worker stops a plan" do
    change
    allow_any_instance_of(Runs::ProposeJob).to receive(:terraform_plan).and_raise(Runs::Failure.new("interrupted", "the worker stopped terraform")) # rubocop:disable RSpec/AnyInstance
    expect(propose!).to have_attributes(state: "failed", failure: "the worker stopped terraform", put_back_left_out: {})
    expect(Run.where(job_type: "propose").last.failure_reason).to eq("interrupted")
  end

  it "isn't its first tenant's once that is left out, and keeps an instance's name as it is" do
    change
    allow(PutBackRequest).to receive(:unapplied_words).and_call_original
    allow(PutBackRequest).to receive(:unapplied_words).with("ci").and_return("ci-1 is suspended: resume it first.")
    propose!
    expect(change).to have_attributes(root: "lab", roots: %w[lab shop], put_back_left_out: { "ci" => "ci-1 is suspended: resume it first." })
    expect(%w[ci lab shop].map { [ ChangeRequest.for_tenant(_1, []).exists?(change.id), ChangeRequest.open_on(_1).exists?(change.id) ] }).to eq([ [ false, false ], [ true, true ], [ true, true ] ])
    allow(PutBackRequest).to receive(:unapplied_words).with("ci").and_return(nil)
    expect(apply!).to have_attributes(state: "waiting_for_approval", root: "ci", roots: names) # asked again: it can be planned now
  end

  it "says that one couldn't be planned where nothing says why" do
    answer("broken_ci", "\n")
    allow(Runs::Why::Finder).to receive(:new).and_raise(ArgumentError)
    propose!
    expect(change.put_back_left_out).to eq("ci" => "It couldn't be planned.")
    allow(Runs::Why::Finder).to receive(:new).and_return(instance_double(Runs::Why::Finder, find: nil))
    change.reject!(actor: operator)
    again = PutBackSeveralRequest.new(tenants: Tenant.current.where(key: names).to_a).submit!(actor: operator)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
    expect(again.reload.put_back_left_out).to eq("ci" => "It couldn't be planned.")
  end

  it "has no part for a tenant with nothing to put back, and ends when that is all of them, or when all are left out" do
    plans!("ci")
    expect(propose!).to have_attributes(put_back_tenants: %w[lab shop], roots: %w[lab shop], put_back_left_out: {})
    change.reject!(actor: operator)
    names.each { plans!(_1) }
    none = PutBackSeveralRequest.new(tenants: Tenant.current.where(key: names).to_a).submit!(actor: operator)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
    expect(none.reload).to have_attributes(state: "failed", failure: "there is nothing to put back: every tenant is as it should be", plan_again?: false)
    expect(Run.where(job_type: "plan").pluck(:root)).to match_array(names)
    names.each { answer("broken_#{_1}", "\n") }
    all = PutBackSeveralRequest.new(tenants: Tenant.current.where(key: names).to_a).submit!(actor: operator)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
    expect(all.reload).to have_attributes(state: "failed", plan_again?: false)
    expect(all.failure).to match(/\ANone of the tenants can be put back\. ci: .+ lab: .+ shop: /)
  end

  it "plans only what is left once its apply stopped partway, and tries a left out one again", :records_steps do
    answer("broken_ci", "\n")
    propose!
    answer("stuck_shop", "")
    expect(apply!).to have_attributes(state: "failed", plan_again?: true)
    expect(ChangeSteps.new(change).to_a.map { [ _1.label, _1.state ] }).to eq([ [ "Final checks", :done ], [ "Put lab back", :done ], [ "Put shop back", :failed ] ])
    page = ChangePage.new(change)
    expect([ page.headline, page.notice.now ]).to eq([ "Couldn't put shop back", "It failed partway, so shop may be partly changed." ])
    %w[broken_ci stuck_shop].each { fake.join(_1).delete }
    expect(change.plan_again!(actor: operator)).to be(true)
    expect(propose!).to have_attributes(state: "waiting_for_approval", roots: %w[ci shop], put_back_left_out: {}, put_back_kept: names)
    expect(change.plan_facts["rows"].map { _1["tenant"] }).to eq(%w[ci shop])
    expect(apply!.state).to eq("applied")
    expect(applied).to eq(%w[lab shop ci shop])
    expect(names).to all(satisfy { ChangeRequest.putting_back(_1).exists?(state: "applied") })
  end

  it "says that none of what is left can be put back, and may still be tried again" do
    propose!
    answer("stuck_lab", "")
    apply!
    %w[lab shop].each { answer("broken_#{_1}", "\n") }
    change.plan_again!(actor: operator)
    expect(propose!).to have_attributes(state: "failed", plan_again?: true, failure: start_with("None of the tenants left can be put back. lab: "))
  end

  it "asks again, applying nothing, when a tenant it was approved for can't be planned any more or a left out one can" do
    propose!
    answer("broken_ci", "\n")
    expect(apply!).to have_attributes(state: "waiting_for_approval", roots: %w[lab shop])
    fake.join("broken_ci").delete
    expect(apply!).to have_attributes(state: "waiting_for_approval", roots: names, put_back_left_out: {})
    expect(applied).to be_empty
    expect(apply!.state).to eq("applied")
  end

  it "checks each by its own tenant: a protected instance, the console's own, and a hostname another change still moves" do
    Instance.find_by!(name: "lab-1").update!(protected: true)
    plans!("lab", planned("module.lab-1.vsphere_virtual_machine.this", "delete", before: old_vm("lab-1")))
    allow(MoveRequest).to receive(:console_named?) { |tenant, name| [ tenant, name ] == %w[shop shop-1] }
    plans!("shop", bigger("shop"))
    propose!
    expect(change.put_back_left_out).to match("lab" => /would destroy lab-1, which is protected/, "shop" => /would power off shop-1, which runs this console/)
    expect(change.roots).to eq([ "ci" ])
  end
end

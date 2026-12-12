require "rails_helper"

# Moving a VM into its project's tenant (ACCESS-SEGMENTS, ADR 0021 section 4): a change of its file, or an override
# beside a hand-written one, applied in place, then the guest restarted, its tenant address awaited, and its DNS record
# planned and applied again.
RSpec.describe "Move change jobs" do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let!(:tenant) { Tenant.create!(project: "fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9") }
  let!(:sandbox) { Instance.create!(project: "fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, ipv4: "10.27.0.22") }
  let(:guest) { instance_double(VsphereGuestinfo, reboot: true) }

  def dns_plan(*extra)
    { "format_version" => "1.2", "configuration" => { "root_module" => {} }, "prior_state" => { "values" => { "root_module" => { "child_modules" => [] } } },
      "resource_changes" => [ { "address" => "module.sandbox.cloudflare_record.this", "module_address" => "module.sandbox", "mode" => "managed", "type" => "cloudflare_record",
                                "change" => { "actions" => [ "update" ], "before" => { "content" => "10.27.0.22" }, "after" => { "content" => "10.27.192.2" } } }, *extra ] }
  end

  # terraform show answers with show_<n>.json for its nth call, if there is one, else plan.json.
  def show(nth, json) = fake.join("show_#{nth}.json").write(json.to_json)

  def check_runs(change)
    runs = [ { status: "completed", conclusion: "success", head_sha: "b" * 40, event: "pull_request", head_branch: change.branch, head_repository: { full_name: "hostilecity/op-works" } } ]
    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/actions/workflows/infra-ci.yml/runs?head_sha=#{'b' * 40}&branch=#{CGI.escape(change.branch)}&event=pull_request&per_page=100")
      .to_return(status: 200, body: { total_count: 1, workflow_runs: runs }.to_json)
  end

  before do
    fake.join("terraform").write(fake.join("terraform").read.sub(%{show) cat "#{fake}/plan.json" ;;},
                                                                 %{show) n=$(( $(cat "#{fake}/shows" 2>/dev/null || echo 0) + 1 )); echo "$n" > "#{fake}/shows"; } +
                                                                 %(if [ -f "#{fake}/show_$n.json" ]; then cat "#{fake}/show_$n.json"; else cat "#{fake}/plan.json"; fi ;;)))
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
    fake.join("files/tf-config/projects/fleet/instance_sandbox.tf").write(%(module "sandbox" {\n  source = "../../modules/vm/imported"\n}\n)) # hand-written
    plan_json(fleet_plan_with("sandbox", "update"))
    show(3, dns_plan) # propose's show, the apply's, then the DNS plan's
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
    allow(guest).to receive(:ipv4).and_return("10.27.0.22", "10.27.192.2")
    allow_any_instance_of(Runs::ApplyJob).to receive(:pause)
  end

  def proposed(instance = sandbox)
    change = MoveRequest.new(instance:).submit!(actor: operator)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    change.reload
  end

  def applied(change = proposed)
    check_runs(change)
    answer("head", merge_sha)
    change.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  it "moves a hand-written VM with an override beside its file, restarts it, waits for its tenant address and applies its DNS record" do
    change = proposed
    expect(change).to have_attributes(kind: "move", state: "waiting_for_approval", title: "Move sandbox into tenant fleet",
                                      paths: [ "tf-config/projects/fleet/instance_sandbox_override.tf" ], instance_name: "sandbox")
    expect(change.file_operations.sole.last.content).to include(%(module "sandbox" {\n  network_id = module.placement.tenant_network_id\n}))
    expect(tool_calls("git", "add").sole["args"].last).to eq("tf-config/projects/fleet/instance_sandbox_override.tf")

    ChangeRequest.create!(project: "network", title: "x", kind: "access", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator),
                          files: [ { "access" => { "name" => "sandbox", "state" => { "network" => "protected", "host" => "sandbox-vm.hostilecity.net", "exposures" => {}, "grants" => [],
                                                                                     "egress" => [ { "id" => "e000001", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] } } } ])
    change = applied(change)
    expect(change.state).to eq("applied")
    expect(tool_calls("terraform", "apply").size).to eq(2) # the network card, then the DNS record
    follow = ChangeRequest.where(kind: "access").order(:id).last
    expect(follow).to have_attributes(state: "proposing", title: "sandbox's access follows it into tenant fleet")
    expect(follow.files.first.dig("access", "state")).to include("network" => "tenant", "tenant" => "fleet")
    expect(lines(change.apply_run).join("\n")).to include("Change ##{follow.id} moves sandbox's access rules into tenant fleet: its egress becomes the tenant's.")
    expect(guest).to have_received(:reboot).with("sandbox").once
    log = lines(change.apply_run).join("\n")
    expect(log).to include("Restarting sandbox so it asks the tenant's DHCP for an address.", "sandbox has 10.27.192.2 on tenant fleet's 10.27.192.0/28.",
                           "Applied sandbox's DNS record.", "Update anything that still holds 10.27.0.22: fleet-cmdb's host record", "TRUSTED_PROXIES")
    expect(Tenant.placed?(sandbox)).to be(true)
    expect(MoveRequest.new(instance: sandbox).refusal).to eq("sandbox is in tenant fleet.")
  end

  it "moves a VM whose file the console generated by writing it again with the tenant's port group" do
    values = { "name" => "stg", "network" => "protected", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "fleet_agent" => false,
               "image_ovf" => "/rails/storage/images/d.ova" }
    stg = Instance.create!(project: "fleet", name: "stg", address: "module.stg", in_git: true, in_state: true, ipv4: "10.27.0.30")
    ChangeRequest.create!(project: "fleet", title: "Request stg", kind: "request", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago,
                          files: [ { "write" => values } ], **ChangeRequest.requested_by(operator))
    fake.join("files/tf-config/projects/fleet/instance_stg.tf").write(Generated::InstanceFile.new(project: "fleet", **values.symbolize_keys).content)
    plan_json(fleet_plan_with("stg", "update"))
    show(3, dns_plan.tap { _1["resource_changes"].first.merge!("address" => "module.stg.cloudflare_record.this[0]") })
    allow(guest).to receive(:ipv4).and_return("10.27.192.3")
    change = proposed(stg)
    expect(change.files.sole["write"]).to include("network" => "tenant", "name" => "stg")
    expect(change.paths).to eq([ "tf-config/projects/fleet/instance_stg.tf" ])
    change = applied(change)
    expect(change.state).to eq("applied")
    expect(guest).not_to have_received(:reboot) # it already had its tenant address
    expect(Tenant.placed?(stg)).to be(true)
    expect(lines(change.apply_run).join("\n")).to include("stg has 10.27.192.3 on tenant fleet's 10.27.192.0/28.")
  end

  it "keeps the move applied when its access change can't open" do
    allow(AccessRequest).to receive(:follow_move!).and_raise(ActiveRecord::ConnectionTimeoutError)
    change = applied
    expect(change.state).to eq("applied")
    expect(lines(change.apply_run).last).to eq("Couldn't open the change that moves sandbox's access rules (ConnectionTimeoutError); its Access card does it with its next change.")
  end

  it "waits for a restart by hand when vSphere won't restart the guest" do
    allow(guest).to receive(:reboot).and_raise(VsphereGuestinfo::Error, "the host answered HTTP 500: Permission to perform this operation was denied.")
    change = applied
    expect(change.state).to eq("applied")
    expect(lines(change.apply_run).join("\n")).to include("vSphere wouldn't restart sandbox (the host answered HTTP 500: Permission to perform this operation was denied.): restart it by hand now")
  end

  it "fails, merged for Plan again, when no tenant address comes, the DNS plan changes more, or vSphere can't be read" do
    allow(guest).to receive(:ipv4).and_return("10.27.0.22")
    stub_const("Runs::ApplyJob::MOVE_TIMEOUT", 0.seconds)
    change = applied
    expect(change).to have_attributes(state: "failed", merge_sha:, plan_again?: true,
                                      failure: "sandbox has no address on 10.27.192.0/28 after 0 minutes: check that the uplink carries VLAN 2701 and that Kea serves t_fleet, then Plan again")
    expect(tool_calls("terraform", "apply").size).to eq(1)

    other = { "address" => "module.fleet.vsphere_virtual_machine.this", "module_address" => "module.fleet", "mode" => "managed", "type" => "vsphere_virtual_machine",
              "change" => { "actions" => [ "update" ], "before" => {}, "after" => {} } }
    FileUtils.rm_f(fake.join("shows"))
    show(2, dns_plan(other))
    allow(guest).to receive(:ipv4).and_return("10.27.192.2")
    expect(change.plan_again!(actor: operator)).to be(true)
    plan_json(fleet_plan_with("sandbox", "update"))
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    change.reload.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true)
    FileUtils.rm_f(fake.join("shows"))
    show(2, dns_plan(other))
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    expect(change.reload).to have_attributes(state: "failed", failure: start_with("the plan for sandbox's DNS record also changes module.fleet.vsphere_virtual_machine.this"))

    allow(guest).to receive(:ipv4).and_raise(Integrations::Http::Unreachable, "esxi.lan didn't answer")
    change.update_columns(state: "waiting_for_approval")
    change.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true)
    FileUtils.rm_f(fake.join("shows"))
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    expect(change.reload.failure).to eq("sandbox's network card moved, but the worker couldn't read it over the vSphere API (esxi.lan didn't answer): Plan again once it can")
  end

  it "says when the DNS record already has the new address, and stops if the tenant isn't ready any more" do
    show(3, dns_plan.merge("resource_changes" => []))
    allow(guest).to receive(:ipv4).and_return("10.27.192.2")
    change = applied
    expect(change.state).to eq("applied")
    expect(lines(change.apply_run).join("\n")).to include("sandbox's DNS record already has its new address.")

    stg = Instance.create!(project: "fleet", name: "stg", address: "module.stg", in_git: true, in_state: true)
    fake.join("files/tf-config/projects/fleet/instance_stg.tf").write(%(module "stg" {}\n))
    plan_json(fleet_plan_with("stg", "update"))
    FileUtils.rm_f(fake.join("shows"))
    answer("head", main_sha)
    moving = proposed(stg)
    tenant.update!(state: "deleting")
    moving = applied(moving)
    expect(moving).to have_attributes(state: "failed", failure: "fleet has no ready tenant any more: stg's network card moved, but nothing else was done")
  end

  it "refuses an override already on main, and a plan that would replace the VM" do
    fake.join("files/tf-config/projects/fleet/instance_sandbox_override.tf").write("by hand\n")
    expect(proposed).to have_attributes(state: "failed", failure: include("instance_sandbox_override.tf wasn't generated by the console"))
    FileUtils.rm(fake.join("files/tf-config/projects/fleet/instance_sandbox_override.tf"))
    plan_json(fleet_plan_with("sandbox", "replace"))
    expect(proposed).to have_attributes(state: "failed", failure: "the plan would replace module.sandbox, which a move never does: nothing was changed")
  end
end

require "rails_helper"

# Moving a VM into its project's tenant (ACCESS-SEGMENTS, ADR 0021 section 4): its generated file written again with the
# tenant's port group, applied in place, then the guest restarted, its tenant address awaited, and its DNS record
# planned and applied again.
RSpec.describe "Move change jobs" do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let!(:tenant) { new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true).tap { mapped_vm! } }
  # Converted to the generated form by hand (owner, 2026-12-12): the last plan found its values in main's file.
  let(:converted) do
    { "name" => "sandbox", "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "Hard disk 1", "fleet_agent" => true }
  end
  let!(:sandbox) do
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, ipv4: "10.27.0.22", network: "public",
                     file_values: converted, observed_at: Time.current)
  end
  let(:guest) { instance_double(VsphereGuestinfo, reboot: true, dhcp: true) }

  # The plan of a move: the VM's network card from the legacy port group to the tenant's. vm: :move, :drift (num_cpus
  # too), :replace or :none (nothing to change, the card already moved).
  def move_plan(name = "sandbox", vm: :move, extra: [])
    card = ->(network) { [ { "network_id" => network, "adapter_type" => "vmxnet3", "mac_address" => "00:50:56:aa:bb:cc" } ] }
    before = { "name" => name, "num_cpus" => 1, "memory" => 2048, "default_ip_address" => "10.27.0.22", "network_interface" => card.("net-legacy") }
    after = before.except("default_ip_address").merge("network_interface" => card.(vm == :none ? "net-legacy" : "net-tenant"))
    after["num_cpus"] = 2 if vm == :drift
    actions = { move: %w[update], drift: %w[update], replace: %w[delete create], delete: %w[delete], none: %w[no-op] }.fetch(vm)
    { "format_version" => "1.2", "configuration" => { "root_module" => { "module_calls" => { name => { "source" => "../../modules/vm" } } } },
      "prior_state" => { "values" => { "root_module" => { "child_modules" => [ { "address" => "module.#{name}", "resources" => [ { "mode" => "managed", "type" => "vsphere_virtual_machine", "values" => before } ] } ] } } },
      "resource_changes" => [ { "address" => "module.#{name}.vsphere_virtual_machine.vm", "module_address" => "module.#{name}", "mode" => "managed", "type" => "vsphere_virtual_machine",
                                "change" => { "actions" => actions, "before" => before, "after" => after,
                                              "after_unknown" => { "default_ip_address" => true, "network_interface" => [ { "mac_address" => false } ] } } }, *extra ] }
  end

  def record_change(name = "sandbox", index: "")
    { "address" => "module.#{name}.cloudflare_record.this#{index}", "module_address" => "module.#{name}", "mode" => "managed", "type" => "cloudflare_record",
      "change" => { "actions" => [ "update" ], "before" => { "content" => "10.27.0.22" }, "after" => { "content" => "10.27.192.2" } } }
  end

  def dns_plan(*extra) = move_plan(vm: :none).merge("resource_changes" => [ record_change, *extra ])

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
    fake.join("files/tf-config/projects/fleet/instance_sandbox.tf").write(Generated::InstanceFile.new(tenant: "legacy/fleet", **converted.symbolize_keys).content)
    # Legacy fleet's root keeps the lookup for its mapped tenant (ADR 0023 point 1's exception), as the move needs.
    fake.join("files/tf-config/projects/fleet/providers.tf").write(%(  tenant_port_group = try(var.tenants["fleet"].interface, null) == null ? null : var.tenants["fleet"].name\n))
    plan_json(move_plan)
    show(3, dns_plan) # propose's show, the apply's, then the DNS plan's
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
    allow(guest).to receive(:ipv4).and_return("10.27.0.22", "10.27.192.1", "10.27.192.2") # the gateway's address is never the VM's
    allow_any_instance_of(Runs::ApplyJob).to receive(:pause)
  end

  def proposed(instance = sandbox)
    change = MoveRequest.new(instance:).submit!(actor: operator)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    change.reload
  end

  def approve_and_apply(change)
    change.reload.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  def applied(change = proposed)
    check_runs(change)
    answer("head", merge_sha)
    approve_and_apply(change)
  end

  def plan_again(change, dns)
    expect(change.plan_again!(actor: operator)).to be(true)
    FileUtils.rm_f(fake.join("shows"))
    show(2, dns)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    change.reload
  end

  it "writes a converted file again with the tenant's port group, restarts the VM, waits for its tenant address and applies its DNS record" do
    allow(Runs::TerraformLock).to receive(:hold).and_call_original
    change = proposed
    expect(change).to have_attributes(kind: "move", state: "waiting_for_approval", title: "Move sandbox onto tenant fleet's network",
                                      paths: [ "tf-config/projects/fleet/instance_sandbox.tf" ], instance_name: "sandbox")
    expect(change.file_operations.sole.last.content).to include(%(source = "../../modules/vm"\n), %(disk_label  = "Hard disk 1"), "network_id  = module.placement.tenant_network_id")
    expect(tool_calls("git", "add").sole["args"].last).to eq("tf-config/projects/fleet/instance_sandbox.tf")
    expect(guest).to have_received(:dhcp).with("sandbox")

    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator),
                          files: [ { "access" => { "name" => "sandbox", "state" => { "network" => "protected", "host" => "sandbox-vm.hostilecity.net", "exposures" => {}, "grants" => [],
                                                                                     "egress" => [ { "id" => "e000001", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] } } } ])
    change = applied(change)
    expect(change.state).to eq("applied")
    expect(tool_calls("terraform", "apply").size).to eq(2) # the network card, then the DNS record
    follow = ChangeRequest.where(kind: "access").order(:id).last
    expect(follow).to have_attributes(state: "proposing", title: "sandbox's access follows it onto tenant fleet")
    expect(follow.files.first.dig("access", "state")).to include("network" => "tenant", "tenant" => "fleet")
    expect(lines(change.apply_run).join("\n")).to include("Change ##{follow.id} moves sandbox's access rules onto tenant fleet: its egress becomes the tenant's.")
    expect(tool_calls("terraform", "plan").last["args"]).to include("-target=module.sandbox.cloudflare_record.this")
    expect(Runs::TerraformLock).to have_received(:hold).with("legacy/fleet").twice # the apply's, then the DNS plan and apply's
    expect(guest).to have_received(:reboot).with("sandbox").once
    log = lines(change.apply_run).join("\n")
    expect(log).to include("Restarting sandbox so it asks the tenant's DHCP for an address.", "sandbox has 10.27.192.2 on tenant fleet's 10.27.192.0/28.",
                           "Applied sandbox's DNS record.", "Update anything that still holds 10.27.0.22: fleet-cmdb's host record", "TRUSTED_PROXIES")
    expect(Run.where(job_type: "plan", root: "legacy/fleet").count).to eq(1) # the refresh, started once
    expect(Tenant.placed?(sandbox)).to be(true)
    expect(MoveRequest.new(instance: sandbox).refusal).to eq("sandbox is on tenant fleet's network.")
  end

  it "moves a VM whose file the console generated, its record counted" do
    values = { "name" => "stg", "network" => "protected", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "fleet_agent" => false,
               "image_ovf" => "/rails/storage/images/d.ova" }
    stg = Instance.create!(tenant: "legacy/fleet", name: "stg", address: "module.stg", in_git: true, in_state: true, ipv4: "10.27.0.30")
    ChangeRequest.create!(root: "legacy/fleet", title: "Request stg", kind: "request", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago,
                          files: [ { "write" => values } ], **ChangeRequest.requested_by(operator))
    fake.join("files/tf-config/projects/fleet/instance_stg.tf").write(Generated::InstanceFile.new(tenant: "legacy/fleet", **values.symbolize_keys).content)
    plan_json(move_plan("stg"))
    show(3, move_plan("stg", vm: :none).merge("resource_changes" => [ record_change("stg", index: "[0]") ]))
    allow(guest).to receive(:ipv4).and_return("10.27.192.3")
    change = proposed(stg)
    expect(change.files.sole["write"]).to include("network" => "tenant", "name" => "stg")
    change = applied(change)
    expect(change.state).to eq("applied")
    expect(guest).not_to have_received(:reboot) # it already had its tenant address
    expect(Tenant.placed?(stg)).to be(true)
    expect(lines(change.apply_run).join("\n")).to include("stg has 10.27.192.3 on tenant fleet's 10.27.192.0/28.")
  end

  it "says when an open access change keeps the access file from following yet (review of #230)" do
    change = proposed
    open = ChangeRequest.propose!(root: "network", title: "x", kind: "access", actor: operator,
                                  files: [ { "access" => { "name" => "sandbox", "state" => { "network" => "public", "host" => "sandbox-vm.hostilecity.net", "exposures" => {}, "grants" => [],
                                                                                             "egress" => [ { "id" => "e000001", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] } } } ])
    change = applied(change)
    expect(change.state).to eq("applied")
    expect(lines(change.apply_run)).to include("Change ##{open.id} for sandbox's access is open, so its access file isn't moved onto tenant fleet yet: its Access card does it with its next change.")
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

  it "stops when vSphere has no VM by that name to restart" do
    allow(guest).to receive(:reboot).and_return(false)
    allow(guest).to receive(:ipv4).and_return(nil)
    expect(applied).to have_attributes(state: "failed", plan_again?: true, failure: "vSphere has no VM named sandbox to restart: its network card moved; find it, then Plan again")
  end

  it "fails, merged for Plan again, when no tenant address comes, the DNS plan changes more, or vSphere can't be read; and refreshes the instances each time" do
    allow(guest).to receive(:ipv4).and_return("10.27.0.22")
    stub_const("Runs::ApplyJob::MOVE_TIMEOUT", 0.seconds)
    change = applied
    expect(change).to have_attributes(state: "failed", merge_sha:, plan_again?: true,
                                      failure: "sandbox has no address on 10.27.192.0/28 after 0 minutes: check that its network uses DHCP, not a static address, " \
                                               "that the uplink carries VLAN 2701 and that Kea serves t_fleet, then Plan again")
    expect(tool_calls("terraform", "apply").size).to eq(1)
    expect(Run.where(job_type: "plan", root: "legacy/fleet").count).to eq(1) # the network card moved: the instances are read again

    # Plan again: the card has moved, so the VM plans no change, and its record is still to update (review of part 3).
    other = { "address" => "module.fleet.vsphere_virtual_machine.this", "module_address" => "module.fleet", "mode" => "managed", "type" => "vsphere_virtual_machine",
              "change" => { "actions" => [ "update" ], "before" => {}, "after" => {} } }
    plan_json(dns_plan)
    allow(guest).to receive(:ipv4).and_return("10.27.192.2")
    change = plan_again(change, dns_plan(other))
    expect(change.state).to eq("waiting_for_approval")
    FileUtils.rm_f(fake.join("shows"))
    show(2, dns_plan(other))
    change = approve_and_apply(change)
    expect(change).to have_attributes(state: "failed", failure: start_with("the plan for sandbox's DNS record also changes module.fleet.vsphere_virtual_machine.this"))

    allow(guest).to receive(:ipv4).and_raise(Integrations::Http::Unreachable, "esxi.lan didn't answer")
    change.update_columns(state: "waiting_for_approval")
    FileUtils.rm_f(fake.join("shows"))
    change = approve_and_apply(change)
    expect(change.failure).to eq("sandbox's network card moved, but the worker couldn't read it over the vSphere API (esxi.lan didn't answer): Plan again once it can")
  end

  it "says when the DNS record already has the new address, and stops if the tenant isn't ready any more" do
    show(3, dns_plan.merge("resource_changes" => []))
    allow(guest).to receive(:ipv4).and_return("10.27.192.2")
    change = applied
    expect(change.state).to eq("applied")
    expect(lines(change.apply_run).join("\n")).to include("sandbox's DNS record already has its new address.")

    stg = Instance.create!(tenant: "legacy/fleet", name: "stg", address: "module.stg", in_git: true, in_state: true, network: "public", file_values: converted.merge("name" => "stg"))
    fake.join("files/tf-config/projects/fleet/instance_stg.tf").write(Generated::InstanceFile.new(tenant: "legacy/fleet", **converted.merge("name" => "stg").symbolize_keys).content)
    plan_json(move_plan("stg"))
    FileUtils.rm_f(fake.join("shows"))
    answer("head", main_sha)
    moving = proposed(stg)
    tenant.update!(state: "deleting")
    moving = applied(moving)
    expect(moving).to have_attributes(state: "failed", failure: "fleet (Legacy) has no ready tenant's network any more: stg's network card moved, but nothing else was done")
  end

  it "refuses a plan that replaces or deletes the VM, changes more of it than its card, changes more of its module, or doesn't move it" do
    FileUtils.rm_f(fake.join("show_3.json"))
    plan_json(move_plan(vm: :replace))
    expect(proposed).to have_attributes(state: "failed", failure: "The plan would replace sandbox, deleting its disks: refused. Nothing was changed.")
    plan_json(move_plan(vm: :delete))
    expect(proposed).to have_attributes(state: "failed", failure: "the plan would delete module.sandbox, which a move never does: nothing was changed")
    plan_json(move_plan(vm: :drift))
    expect(proposed).to have_attributes(state: "failed", failure: "the plan would also change module.sandbox's num_cpus, which a move never does: nothing was changed")
    plan_json(move_plan(extra: [ record_change ]))
    expect(proposed).to have_attributes(state: "failed", failure: "the plan would also change module.sandbox.cloudflare_record.this (update), which a move never does: nothing was changed")
    plan_json(dns_plan)
    expect(proposed).to have_attributes(state: "failed", failure: "the plan doesn't change module.sandbox's network card, which a move must: nothing was changed")
  end

  # Since TENANT-CREATE's hand edit, main's providers.tf decides whether an in-place move can work (review of #246).
  it "refuses an in-place move when main's legacy root passes no tenant's port group" do
    fake.join("files/tf-config/projects/fleet/providers.tf").write(%(module "placement" {\n  source = "../../modules/placement"\n}\n))
    change = MoveRequest.new(instance: sandbox).submit!(actor: operator)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    expect(change.reload).to have_attributes(state: "failed", failure: "tf-config/projects/fleet/providers.tf on main passes no tenant's port group (TENANT-CREATE's hand edit), " \
                                                                      "so sandbox can't move in place: it moves into a new tenant with TENANT-MOVE")
    expect(tool_calls("git", "push")).to be_empty
  end

  it "refuses a VM whose guest tools report a static address, and says when they don't say" do
    allow(guest).to receive(:dhcp).and_return(false)
    expect(proposed).to have_attributes(state: "failed", failure: "sandbox's guest tools report a static IPv4 address: set its network to DHCP first, or it keeps its legacy address after the move")
    expect(ChangeRequest.last.pr_number).to be_nil

    allow(guest).to receive(:dhcp).and_return(nil)
    change = proposed
    expect(change.state).to eq("waiting_for_approval")
    expect(lines(change.plan_run).join("\n")).to include("sandbox's guest tools don't say whether it uses DHCP: make sure it does")

    change.update_columns(state: "rejected")
    allow(guest).to receive(:dhcp).and_raise(VsphereGuestinfo::Error, "the host answered HTTP 500")
    change = proposed
    expect(lines(change.plan_run).join("\n")).to include("Couldn't ask vSphere whether sandbox uses DHCP (the host answered HTTP 500): make sure it does before approving.")
  end
end

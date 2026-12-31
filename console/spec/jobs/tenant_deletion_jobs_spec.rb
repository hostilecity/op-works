require "rails_helper"

# Deleting a tenant (ACCESS-SEGMENTS part 5, ADR 0021 section 5, "Deleting"): a change drops its interface (its rules go),
# the worker unassigns the interface in OPNsense, and a change removes its VLAN device, then its port group, under one
# approval; then the row goes.
RSpec.describe "Tenant deletion jobs" do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let(:opnsense) { "https://opnsense.lan" }
  let!(:tenant) { new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", vlan_device: "vlan05", interface_identifier: "opt9") }
  let(:assigned) { { "identifier" => "opt9", "descr" => "t_fleet", "if" => "vlan05", "ipaddr" => "10.27.192.1/28", "lock" => "1" } }
  let(:lan) { { "identifier" => "lan", "descr" => "PROTECTED", "if" => "igb1", "ipaddr" => "10.27.0.1/24", "lock" => "0" } }

  def resource(address, type, actions) = { "address" => address, "mode" => "managed", "type" => type, "change" => { "actions" => actions, "before" => { "name" => address }, "after" => nil } }

  def root_plan(*changes) = { "format_version" => "1.2", "resource_changes" => changes, "configuration" => { "root_module" => {} }, "prior_state" => { "values" => { "root_module" => { "child_modules" => [] } } } }

  def plans(host: root_plan, network: root_plan)
    fake.join("plan_host.json").write(host.to_json)
    fake.join("plan_network.json").write(network.to_json)
  end

  let(:rules) { [ resource('module.tenant["fleet"].opnsense_firewall_filter.last[0]', "opnsense_firewall_filter", [ "delete" ]), resource('module.tenant["fleet"].opnsense_kea_subnet.this[0]', "opnsense_kea_subnet", [ "delete" ]) ] }
  let(:device) { resource('module.tenant["fleet"].opnsense_interfaces_vlan.this', "opnsense_interfaces_vlan", [ "delete" ]) }
  let(:port_group) { resource('vsphere_host_port_group.tenant["fleet"]', "vsphere_host_port_group", [ "delete" ]) }

  def rows(*rows) = { status: 200, body: { rows: }.to_json }

  def ok(path, answer = { result: "saved" }) = stub_request(:post, "#{opnsense}/api/#{path}").to_return(status: 200, body: answer.to_json)

  def check_runs(change, *answers) = stub_ci(*(answers.presence || [ ci_passed ]), branch: change.branch)

  before do
    Integration.transaction do
      Integration.for("opnsense").change!(settings: { url: opnsense }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator)
      Integration.for("vsphere_network").change!(settings: { server: "esxi.lan", user: "op-works-net" }, secret: "net-#{'n' * 20}", actor: operator)
    end
    # Main holds fleet with its interface: change 2, applied.
    ChangeRequest.create!(root: "network", title: "Tenant fleet: rules on opt9", kind: "tenant", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago,
                          files: [ { "tenants" => { "tenant" => "fleet", "step" => "assign", "entries" => Tenant.file_entries } } ], **ChangeRequest.requested_by(operator))
    FileUtils.mkdir_p([ fake.join("files/tf-config/projects/network"), fake.join("files/tf-config/projects/host"), fake.join("files/tf-config/generated") ])
    fake.join("files/tf-config/generated/tenants.tfvars").write(Generated::TenantsFile.for([ tenant ]).content)
    fake.join("terraform").write(fake.join("terraform").read
      .sub(%{show) cat "#{fake}/plan.json" ;;}, %{show) f="#{fake}/plan_$(basename "$PWD").json"; if [ -f "$f" ]; then cat "$f"; else cat "#{fake}/plan.json"; fi ;;}))
    plans(network: root_plan(*rules))
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:put, %r{https://api.github.com/repos/hostilecity/op-works/pulls/\d+/merge})
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:get, "#{opnsense}/api/kea/dhcpv4/get").to_return(status: 200, body: { dhcpv4: { general: { interfaces: { lan: { selected: "1" }, opt9: { selected: "1" } } } } }.to_json)
    ok("kea/dhcpv4/set")
    ok("kea/service/reconfigure", status: "ok")
    ok("interfaces/assignment/reconfigure", status: "ok")
  end

  def propose(change)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    change.reload
  end

  def apply(change)
    check_runs(change)
    answer("head", merge_sha)
    change.approve!(actor: operator, plan_hash: change.plan_hash)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  it "drops the rules, unassigns the interface, removes the VLAN device and then the port group, and frees the VLAN and /28" do
    drop = propose(TenantDeletion.new(tenant:).submit!(actor: operator))
    expect(drop).to have_attributes(kind: "tenant", tenant_step: "drop", roots: [ "network" ], state: "waiting_for_approval", title: "Tenant fleet: remove its rules from opt9")
    expect(drop.files.first.dig("tenants", "entries").sole["interface"]).to be_nil
    expect(tenant.reload).to have_attributes(state: "deleting", delete_change_request_id: drop.id)
    expect(AuditEvent.where(action: Audit::Actions::TENANT_DELETING).count).to eq(1)

    drop = apply(drop)
    expect(drop.state).to eq("applied")
    unassign = Run.find_by!(job_type: "tenant_unassign")
    expect(unassign.parameters).to eq("tenant" => "fleet", "step" => "unassign")
    expect(lines(drop.apply_run).last).to eq("Unassigning t_fleet's interface in OPNsense in a run of its own.")

    stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan, assigned), rows(lan, assigned), rows(lan, assigned), rows(lan))
    unlock = ok("interfaces/assignment/set_item/opt9")
    delete = ok("interfaces/assignment/del_item/opt9", result: "deleted")
    plans(network: root_plan(device), host: root_plan(port_group))
    Runs::TenantUnassignJob.perform_now(unassign.id)
    expect(unassign.reload).to have_attributes(state: "succeeded", summary: start_with("t_fleet is unassigned; change #"))
    expect(unlock).to have_been_requested
    expect(delete).to have_been_requested
    expect(a_request(:post, "#{opnsense}/api/kea/dhcpv4/set").with(body: { dhcpv4: { general: { interfaces: "lan" } } }.to_json)).to have_been_made
    remove = tenant.reload.delete_change_request
    expect(tenant).to have_attributes(interface_identifier: nil, unassigned_at: be_present)
    expect(remove).to have_attributes(tenant_step: "remove", roots: %w[network host], files: [ include("tenants" => include("entries" => [])) ])

    # Its deploy key, from before a key was one instance's, goes with it.
    key = fake.join("files/#{Generated::DeployKeyFile.path_for('fleet')}").tap { _1.dirname.mkpath }
    key.write(Generated::DeployKeyFile.new(tenant: "fleet", public_key:).content)
    SshKey.create!(kind: "deploy", tenant: "fleet", name: "fleet", public_key: public_key(:second), fingerprint: console_key(:second))
    remove = propose(remove)
    expect(remove.paths).to eq([ Generated::TenantsFile::PATH, Generated::DeployKeyFile.path_for("fleet") ])
    expect(SshKey.count).to eq(1)
    answer("parent", merge_sha) # the second merge's first parent: main as the remove change was planned on it
    remove = apply(remove)
    expect(remove.state).to eq("applied")
    expect(tool_calls("terraform", "apply").map { _1["dir"][%r{projects/\w+\z}] }.last(2)).to eq(%w[projects/network projects/host])
    expect([ Tenant.exists?(key: "fleet"), SshKey.count ]).to eq([ false, 0 ])
    expect(lines(remove.apply_run).last).to eq("Tenant fleet is deleted: VLAN 2701 and 10.27.192.0/28 are free again.")
    expect(AuditEvent.where(action: Audit::Actions::TENANT_DELETED).count).to eq(1)
  end

  it "records the drop's step and the unassignment, then the removal's two (CHANGE-STEPS)", :records_steps do
    drop = apply(propose(TenantDeletion.new(tenant:).submit!(actor: operator)))
    expect(steps_of(drop)).to eq([ "final_checks done", "remove_tenant_rules done", "unassign_interface follows" ])
    unassign = Run.find_by!(job_type: "tenant_unassign")
    expect(drop.steps.last.run).to eq(unassign)

    stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan, assigned), rows(lan, assigned), rows(lan, assigned), rows(lan))
    ok("interfaces/assignment/set_item/opt9")
    ok("interfaces/assignment/del_item/opt9", result: "deleted")
    plans(network: root_plan(device), host: root_plan(port_group))
    Runs::TenantUnassignJob.perform_now(unassign.id)
    remove = propose(tenant.reload.delete_change_request)
    answer("parent", merge_sha)
    expect(steps_of(apply(remove))).to eq([ "final_checks done", "delete_firewall_network done", "delete_host_network done" ])
  end

  # Past the drop and the unassignment: main holds fleet without its interface, and OPNsense has none.
  def unassigned_on_main
    tenant.update!(state: "deleting", interface_identifier: nil, unassigned_at: Time.current)
    ChangeRequest.create!(root: "network", title: "Tenant fleet: remove its rules", kind: "tenant", state: "applied", merge_sha: "e" * 40, merged_at: Time.current,
                          files: [ { "tenants" => { "tenant" => "fleet", "step" => "drop", "entries" => tenant.deletion_entries("drop") } } ], **ChangeRequest.requested_by(operator))
  end

  # TENANT-CREATE: a new tenant's root on main, as change 1 wrote it, goes with the remove step, once the worker has read
  # its state, under its lock, and found no resource in it, and no legacy root passes the tenant its port group.
  describe "its root (TENANT-CREATE)" do
    before do
      tenant.update!(root_written: true)
      Generated::TenantRoot.files(tenant: "fleet", bucket: "tf-state-example").each do |file|
        FileUtils.mkdir_p(fake.join("files", File.dirname(file.path)))
        fake.join("files", file.path).write(file.content)
      end
      unassigned_on_main
      plans(network: root_plan(device), host: root_plan(port_group))
    end

    def state(*resources) = answer("state.json", { version: 4, resources: }.to_json)

    it "deletes its three files with the VLAN device and port group, once its state holds only data sources" do
      allow(Runs::TerraformLock).to receive(:hold).and_call_original
      state({ mode: "data", type: "vsphere_datacenter", name: "datacenter", module: "module.placement" })
      remove = Tenant.transaction { tenant.advance_deletion!(actor: operator) }
      expect(remove).to have_attributes(title: "Delete tenant fleet: its VLAN device and port group and its root", roots: %w[network host],
                                        paths: [ Generated::TenantsFile::PATH, *Generated::TenantRoot.paths("fleet") ])
      remove = propose(remove)
      expect(remove.state).to eq("waiting_for_approval")
      expect(tool_calls("git", "add").sole["args"].drop(2)).to eq([ Generated::TenantsFile::PATH, *Generated::TenantRoot.paths("fleet") ])
      expect(Runs::TerraformLock).to have_received(:hold).with("fleet")
      pull = tool_calls("terraform", "state").sole
      expect(pull["args"]).to eq(%w[state pull])
      expect(pull["dir"]).to end_with("/repo/tf-config/tenants/fleet")
      expect(pull["env"]).to include("GOOGLE_CREDENTIALS" => Integration.for("state_bucket").credential)
      expect(pull["env"].keys.grep(/\ATF_VAR_/)).to be_empty # no provider's credential
      expect(tool_calls("terraform", "plan").map { _1["dir"][%r{projects/\w+\z}] }).to eq(%w[projects/network projects/host])
      expect(tenant.reload).to have_attributes(root_resources: 0, root_checked_at: be_present)
      expect(lines(remove.plan_run)).to include("Tenant fleet's root state holds no resource: its files can go.", "Deleted tf-config/tenants/fleet/backend.tf")

      expect(apply(remove).state).to eq("applied")
      expect(tool_calls("terraform", "state").size).to eq(2) # read again in the apply, before the merge (review of #246)
      expect(Tenant.exists?(key: "fleet")).to be(false)
    end

    it "reads the state again before the merge, and merges nothing when it holds a resource now" do
      state({ mode: "data", type: "vsphere_datacenter", name: "datacenter", module: "module.placement" })
      remove = propose(Tenant.transaction { tenant.advance_deletion!(actor: operator) })
      expect(remove.state).to eq("waiting_for_approval")
      state({ mode: "managed", type: "vsphere_virtual_machine", name: "this", module: "module.web" }) # made by hand since
      remove = apply(remove)
      expect(remove).to have_attributes(state: "waiting_for_approval", merge_sha: nil, approved_plan_hash: nil)
      expect(lines(remove.apply_run).last).to eq("Failed: tenant fleet's root state holds 1 resource (module.web.vsphere_virtual_machine.this): retire or move them out first; nothing was deleted")
      expect(a_request(:put, %r{/pulls/\d+/merge})).not_to have_been_made
      expect(tool_calls("terraform", "apply")).to be_empty
      expect(tenant.reload.root_resources).to eq(1)
    end

    it "is refused while its state holds a resource, or a legacy root still passes it its port group, deleting nothing" do
      state({ mode: "managed", type: "vsphere_virtual_machine", name: "this", module: "module.web" })
      remove = propose(Tenant.transaction { tenant.advance_deletion!(actor: operator) })
      expect(remove).to have_attributes(state: "failed", failure: "tenant fleet's root state holds 1 resource (module.web.vsphere_virtual_machine.this): retire or move them out first; nothing was deleted")
      expect(tenant.reload).to have_attributes(root_resources: 1, state: "deleting")
      expect(tool_calls("git", "push")).to be_empty

      FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
      fake.join("files/tf-config/projects/fleet/providers.tf").write(%(  tenant_port_group = try(var.tenants["fleet"].interface, null)\n))
      tenant.update!(delete_change_request: nil)
      remove = propose(Tenant.transaction { tenant.advance_deletion!(actor: operator) })
      expect(remove.failure).to eq(%(tf-config/projects/fleet/providers.tf still passes tenant fleet's port group (var.tenants["fleet"]): move its instances out, then remove the lines by hand in a reviewed pull request; nothing was deleted))
    end

    # The way out for a tenant whose deletion began with a volume of a retired instance left in it.
    it "waits for a volume left in it, which can be deleted meanwhile, then goes on to its end" do
      path = "volumes/web-old/stats.vmdk"
      file = Generated::VolumesFile.new(tenant: "fleet", name: "web-old", volumes: [ { "name" => "stats", "size_gb" => 20, "path" => path } ])
      on_main = fake.join("files", file.path)
      on_main.write(file.content)
      volume = Volume.create!(tenant: "fleet", address: "vsphere_virtual_disk.web-old_stats", path:, name: "stats", volumes_file: "web-old", declared_gb: 20, recorded_gb: 20, real_gb: 20, observed_at: Time.current)
      allow(VsphereGuestinfo).to receive(:new).and_return(FakeEsxi.new.tap { _1.sizes = [ 20 ] })
      tenant.update!(interface_identifier: "opt9", unassigned_at: nil)

      # The worker unassigns its interface, and asks for no change that its root's state would refuse.
      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan))
      unassign = Tenant.transaction { tenant.advance_deletion!(actor: operator) }
      Runs::TenantUnassignJob.perform_now(unassign.id)
      expect(unassign.reload).to have_attributes(state: "succeeded", summary: "t_fleet is unassigned. Volume stats from web-old is left in tenant fleet: delete it on Disks first.")
      expect(tenant.reload).to have_attributes(delete_change_request: nil, deletion_step: :remove, deletion_stopped?: true)
      expect(TenantDeletion.new(tenant:).submit!(actor: operator)).to be_nil

      disk = { "address" => volume.address, "mode" => "managed", "type" => "vsphere_virtual_disk" }
      held = { "vmdk_path" => path, "size" => 20, "type" => "thin" }
      fake.join("plan_fleet.json").write(root_plan(disk.merge("change" => { "actions" => %w[delete], "before" => held, "after" => nil }))
        .merge("prior_state" => { "values" => { "root_module" => { "resources" => [ disk.merge("values" => held) ] } } }).to_json)
      change = propose(VolumeChangeRequest.new(action: "delete", volume_id: volume.id).submit!(actor: operator))
      expect(change).to have_attributes(state: "waiting_for_approval", failure: nil, paths: [ file.path ])
      change = apply(change)
      expect(change).to have_attributes(state: "applied", failure: nil)
      expect(tool_calls("terraform", "apply").map { _1["dir"][%r{(?:projects|tenants)/\w+\z}] }).to eq(%w[tenants/fleet])

      # The refresh after it sees the volume gone, and the deletion goes on.
      expect(TenantDeletion.new(tenant:).refusal).to start_with("Volume stats")
      on_main.delete
      fake.join("plan_fleet.json").write(root_plan.to_json)
      refresh = Run.find_by!(job_type: "plan", root: "fleet")
      Runs::PlanJob.perform_now(refresh.id)
      expect(refresh.reload.state).to eq("succeeded")
      expect(volume.reload.removed_at).to be_present
      expect(Tenants::Roots.refreshed).not_to include("fleet")

      state
      answer("head", main_sha)
      answer("parent", main_sha)
      remove = propose(TenantDeletion.new(tenant: tenant.reload).submit!(actor: operator))
      expect(remove).to have_attributes(state: "waiting_for_approval", tenant_step: "remove", failure: nil)
      expect(apply(remove)).to have_attributes(state: "applied", failure: nil)
      expect(Tenant.exists?(key: "fleet")).to be(false)
    end

    it "leaves no volumes file behind, whatever its root's state says" do
      state
      fake.join("files/tf-config/tenants/fleet/volumes_web-old.tf").write("# by hand\n")
      remove = propose(Tenant.transaction { tenant.advance_deletion!(actor: operator) })
      expect(remove).to have_attributes(state: "failed", failure: "tf-config/tenants/fleet/volumes_web-old.tf is still on main: refresh, then delete the volumes on Disks first; nothing was deleted")
      expect(tool_calls("git", "push")).to be_empty
    end

    it "says when its root isn't on main, and refuses a state it can't read" do
      FileUtils.rm_rf(fake.join("files/tf-config/tenants"))
      tenant.update!(root_written: false)
      remove = propose(Tenant.transaction { tenant.advance_deletion!(actor: operator) })
      expect(remove.paths).to eq([ Generated::TenantsFile::PATH ])
      expect(lines(remove.plan_run)).to include("tf-config/tenants/fleet isn't on main: no root to check.")

      tenant.update!(root_written: true, delete_change_request: nil)
      remove.update_columns(state: "rejected")
      remove = propose(Tenant.transaction { tenant.advance_deletion!(actor: operator) })
      expect(remove.failure).to eq("tf-config/tenants is not a folder in the repository.") # a delete never makes the folder (review of #246)

      Generated::TenantRoot.files(tenant: "fleet", bucket: "tf-state-example").each do |file|
        FileUtils.mkdir_p(fake.join("files", File.dirname(file.path)))
        fake.join("files", file.path).write(file.content)
      end
      FileUtils.rm(fake.join("files/tf-config/tenants/fleet/.terraform.lock.hcl")) # removed by hand on main
      tenant.update!(delete_change_request: nil)
      remove = propose(Tenant.transaction { tenant.advance_deletion!(actor: operator) })
      expect(remove.failure).to eq("tf-config/tenants/fleet/.terraform.lock.hcl isn't as the remove step expects on main (absent): nothing was pushed")
      answer("state.json", "not json")
      tenant.update!(delete_change_request: nil)
      expect(propose(Tenant.transaction { tenant.advance_deletion!(actor: operator) }).failure).to eq("terraform state pull gave no JSON state")
    end
  end

  it "keeps a remove whose host root failed after the network project applied for Plan again, never clearing the row early (review of #232)" do
    unassigned_on_main
    plans(network: root_plan(device), host: root_plan(port_group))
    fake.join("terraform").write(fake.join("terraform").read.sub(%{apply) [ -f "#{fake}/apply_fails" ] && exit 1;}, %{apply) [ -f "#{fake}/apply_fails_$(basename "$PWD")" ] && exit 1;}))
    answer("apply_fails_host", "")
    remove = apply(propose(Tenant.transaction { tenant.advance_deletion!(actor: operator) }))
    expect(remove).to have_attributes(state: "failed", merge_sha:, plan_again?: true)
    expect(tenant.reload).to have_attributes(state: "deleting", deletion_step: :retry)
    deletion = TenantDeletion.new(tenant:)
    expect(deletion.refusal).to eq("Change ##{remove.id}, this deletion's remove step, is merged but not applied: Plan again it from its page to go on.")
    expect(deletion.submit!(actor: operator)).to be_nil
    expect(remove.reload.state).to eq("failed") # never superseded
    expect { tenant.advance_deletion!(actor: operator) }.to raise_error(ArgumentError, "change ##{remove.id} is merged but not applied: Plan again it")

    FileUtils.rm(fake.join("apply_fails_host"))
    plans(network: root_plan, host: root_plan(port_group)) # the VLAN device is gone already
    expect(remove.plan_again!(actor: operator)).to be(true)
    remove = propose(remove)
    expect(remove.state).to eq("waiting_for_approval")
    remove.approve!(actor: operator, plan_hash: remove.plan_hash)
    Runs::ApplyJob.perform_now(remove.reload.apply_run_id)
    expect(remove.reload.state).to eq("applied")
    expect(Tenant.exists?(key: "fleet")).to be(false)
  end

  it "keeps a stuck drop of its own for Plan again, and refuses a remove plan that forgets or creates" do
    drop = TenantDeletion.new(tenant:).submit!(actor: operator)
    drop.update!(state: "failed", merge_sha: "f" * 40, merged_at: Time.current, failure: "apply failed")
    expect(tenant.reload.deletion_step).to eq(:retry)
    expect(TenantDeletion.new(tenant:).refusal).to start_with("Change ##{drop.id}, this deletion's drop step, is merged but not applied")

    drop.update!(state: "applied")
    unassigned_on_main
    tenant.update!(delete_change_request: nil)
    plans(network: root_plan(device.deep_merge("change" => { "actions" => [ "forget" ] })), host: root_plan(port_group))
    remove = propose(Tenant.transaction { tenant.advance_deletion!(actor: operator) })
    expect(remove.failure).to start_with(%(the plan would change module.tenant["fleet"].opnsense_interfaces_vlan.this (network, forget)))
    plans(network: root_plan(device), host: root_plan(port_group, resource('vsphere_host_port_group.tenant["fleet"]', "vsphere_host_port_group", [ "create" ])))
    tenant.update!(delete_change_request: nil)
    remove = propose(Tenant.transaction { tenant.advance_deletion!(actor: operator) })
    expect(remove.failure).to include("(host, create)")
  end

  it "takes the objects of any of its rails for its own, and never those of a tenant whose name starts as its does (ADR 0026)" do
    plans(network: root_plan(*rules, resource('module.tenant["fleet/private"].opnsense_firewall_filter.last[0]', "opnsense_firewall_filter", [ "delete" ])))
    expect(propose(TenantDeletion.new(tenant:).submit!(actor: operator)).state).to eq("waiting_for_approval")

    [ 'module.tenant["fleet/private"].opnsense_interfaces_vlan.this', 'module.tenant["fleet-2/private"].opnsense_firewall_filter.last[0]', 'module.tenant["fleet/dmz"].opnsense_firewall_filter.last[0]' ].each do |address|
      ChangeRequest.where(state: "waiting_for_approval").update_all(state: "rejected")
      tenant.reload.update!(delete_change_request: nil)
      plans(network: root_plan(*rules, resource(address, "x", [ "delete" ])))
      expect(propose(Tenant.transaction { tenant.advance_deletion!(actor: operator) }).failure).to start_with("the plan would change #{address} (network, delete)"), address
    end
  end

  it "refuses a deletion's plan that touches more than this tenant's own objects, or its VLAN device before the interface is unassigned" do
    plans(network: root_plan(*rules, device))
    drop = propose(TenantDeletion.new(tenant:).submit!(actor: operator))
    expect(drop).to have_attributes(state: "failed", failure: %(the plan would change module.tenant["fleet"].opnsense_interfaces_vlan.this (network, delete), which deleting tenant fleet never does: nothing was changed))

    plans(network: root_plan(*rules, resource('module.tenant["shadetree"].opnsense_firewall_filter.last[0]', "opnsense_firewall_filter", [ "delete" ])))
    drop = propose(TenantDeletion.new(tenant: tenant.reload).submit!(actor: operator))
    expect(drop.failure).to start_with(%(the plan would change module.tenant["shadetree"].opnsense_firewall_filter.last[0] (network, delete)))

    plans(network: root_plan(*rules.map { _1.deep_merge("change" => { "actions" => [ "update" ] }) }))
    expect(propose(TenantDeletion.new(tenant: tenant.reload).submit!(actor: operator)).failure).to include("(network, update)")
  end

  describe "unassigning (Runs::TenantUnassignJob)" do
    before do
      tenant.update!(state: "deleting")
      ChangeRequest.create!(root: "network", title: "Tenant fleet: remove its rules", kind: "tenant", state: "applied", merge_sha: "e" * 40, merged_at: Time.current,
                            files: [ { "tenants" => { "tenant" => "fleet", "step" => "drop", "entries" => tenant.deletion_entries("drop") } } ], **ChangeRequest.requested_by(operator))
    end

    def unassign(step = "unassign")
      run = Runs.start!(job_type: "tenant_unassign", parameters: { tenant: "fleet", step: }, actor: operator)
      Runs::TenantUnassignJob.perform_now(run.id)
      run.reload
    end

    def kea(*selected) = stub_request(:get, "#{opnsense}/api/kea/dhcpv4/get").to_return(status: 200, body: { dhcpv4: { general: { interfaces: { lan: { selected: "1" }, opt9: { selected: selected.include?("opt9") ? "1" : "0" } } } } }.to_json)

    it "asks the owner to unassign it by hand when OPNsense refuses, then checks the hand step, Kea's interfaces too" do
      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan, assigned))
      stub_request(:post, "#{opnsense}/api/kea/dhcpv4/set").to_return(status: 403, body: { message: "Forbidden" }.to_json)
      run = unassign
      expect(run).to have_attributes(state: "failed", failure_reason: "refused")
      expect(tenant.reload.note).to include("Unassign t_fleet by hand", "Interfaces, Assignments", "the tenant's page")
      expect(tenant.deletion_step).to eq(:unassign)

      run = unassign("verify")
      expect(lines(run).last).to eq("Failed: t_fleet is still assigned as opt9: unassign it in OPNsense first")

      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan))
      kea("opt9")
      expect(lines(unassign("verify")).last).to eq("Failed: Kea still serves opt9: take it out of Services, Kea DHCPv4's interfaces first")

      kea
      run = unassign("verify")
      expect(run.state).to eq("succeeded")
      expect(lines(run)).to include("OPNsense lists no assignment described t_fleet.", "Kea's interfaces don't include opt9.")
      expect(tenant.reload).to have_attributes(note: nil, unassigned_at: be_present, delete_change_request: have_attributes(tenant_step: "remove"))
    end

    it "reads the interfaces overview for a key that can't read assignments, and asks again when it can read nothing (review of #232)" do
      overview = "#{opnsense}/api/interfaces/overview/interfaces_info?current=1&rowCount=-1"
      stub_request(:get, %r{/assignment/search_item}).to_return(status: 403, body: { message: "Forbidden" }.to_json)
      stub_request(:get, overview).to_return(rows({ "identifier" => "opt9", "description" => "t_fleet" }))
      expect(lines(unassign("verify")).last).to eq("Failed: OPNsense's interfaces overview still lists t_fleet: unassign it in OPNsense first")

      stub_request(:get, overview).to_return(status: 403, body: { message: "Forbidden" }.to_json)
      stub_request(:get, "#{opnsense}/api/kea/dhcpv4/get").to_return(status: 403, body: { message: "Forbidden" }.to_json)
      run = unassign("verify")
      expect(run).to have_attributes(state: "failed", failure_reason: "refused")
      expect(tenant.reload.note).to start_with("Unchecked: OPNsense's key can't read its assignments or interfaces and Kea's settings")
      expect(tenant.unassigned_at).to be_nil

      run = unassign("confirm")
      expect(run.state).to eq("succeeded")
      expect(lines(run)).to include("Taking the owner's word that t_fleet is unassigned and out of Kea's interfaces: the key couldn't read them to check.")
      expect(tenant.reload.unassigned_at).to be_present
    end

    it "takes the interfaces overview's word when it lists no interface described t_<project>" do
      stub_request(:get, %r{/assignment/search_item}).to_return(status: 403, body: { message: "Forbidden" }.to_json)
      stub_request(:get, "#{opnsense}/api/interfaces/overview/interfaces_info?current=1&rowCount=-1").to_return(rows(lan.merge("description" => "PROTECTED")))
      kea
      run = unassign("verify")
      expect(run.state).to eq("succeeded")
      expect(lines(run)).to include("OPNsense's interfaces overview lists no interface described t_fleet.", "Kea's interfaces don't include opt9.")
    end

    it "confirms without a check only after a check that couldn't read, and goes on when nothing was ever assigned" do
      expect(lines(unassign("confirm")).last).to eq("Failed: t_fleet's hand step wasn't left unchecked: confirm it with the check first")

      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan))
      tenant.update!(interface_identifier: nil)
      run = unassign("verify")
      expect(run.state).to eq("succeeded")
      expect(lines(run)).to include("No identifier was recorded for t_fleet: nothing to look for in Kea's interfaces.")

      tenant.reload.update!(unassigned_at: nil)
      ChangeRequest.where(kind: "tenant", state: %w[proposing waiting_for_approval]).update_all(state: "rejected")
      run = unassign
      expect(run.state).to eq("succeeded")
      expect(lines(run)).to include("No interface is described t_fleet: nothing for Kea to stop serving.", "t_fleet wasn't assigned: nothing to unassign.")
    end

    it "fails as an error when OPNsense stops answering between deleting and applying, and a retry finishes (review of #232)" do
      kea
      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan, assigned), rows(lan, assigned), rows(lan, assigned), rows(lan))
      ok("interfaces/assignment/set_item/opt9")
      ok("interfaces/assignment/del_item/opt9", result: "deleted")
      stub_request(:post, "#{opnsense}/api/interfaces/assignment/reconfigure").to_return(status: 502, body: "").then.to_return(status: 200, body: { status: "ok" }.to_json)
      run = unassign
      expect(run).to have_attributes(state: "failed", failure_reason: "error")
      expect(lines(run).last).to include("try it again from the tenant's page")
      run = unassign
      expect(run.state).to eq("succeeded")
      expect(lines(run)).to include("t_fleet wasn't assigned: nothing to unassign.")
    end

    it "runs one at a time with the assignment, in one concurrency group" do
      expect(Runs::TenantUnassignJob.new(2).concurrency_key).to eq(Runs::TenantAssignJob.new(1).concurrency_key)
      expect(Runs::TenantUnassignJob.new(2).concurrency_key).to eq("opnsense/opnsense_assign")
    end

    it "fails before calling OPNsense when its integration isn't set up or its credential can't be opened" do
      allow_any_instance_of(Integration).to receive(:credential).and_raise(CredentialBox::Unreadable)
      expect(lines(unassign).last).to eq("Failed: OPNsense's saved credential can't be opened by this worker: save it again in Settings, Integrations")
      Integration.for("opnsense").update!(credential_box: nil, credential_set_at: nil)
      expect(lines(unassign).last).to eq("Failed: OPNsense isn't set up in Settings, Integrations")
    end

    it "refuses a tenant not waiting for it, and fails as an error when OPNsense can't be reached" do
      stub_request(:get, %r{/assignment/search_item}).to_raise(Errno::ECONNREFUSED)
      expect(unassign).to have_attributes(state: "failed", failure_reason: "error")
      tenant.update!(state: "ready")
      expect(unassign).to have_attributes(state: "failed", failure_reason: "refused")
    end
  end
end

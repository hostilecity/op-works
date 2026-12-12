require "rails_helper"

# A tenant's creation (ACCESS-SEGMENTS, ADR 0021 section 5, "How it runs"): change 1 plans and applies the host root and
# the network project under one approval, the worker assigns the interface in OPNsense, and change 2 adds the rest.
RSpec.describe "Tenant change jobs" do
  include_context "terraform stand-ins"

  let(:net_password) { "net-#{'n' * 20}" }
  let(:opnsense_key) { "k" * 20 }
  let(:opnsense_secret) { "s" * 40 }
  let(:merge_sha) { "c" * 40 }
  let(:opnsense) { "https://opnsense.lan" }

  def resource(address, type, actions) = { "address" => address, "mode" => "managed", "type" => type, "change" => { "actions" => actions, "before" => nil, "after" => { "name" => address } } }

  def root_plan(*changes) = { "format_version" => "1.2", "resource_changes" => changes, "configuration" => { "root_module" => {} }, "prior_state" => { "values" => { "root_module" => { "child_modules" => [] } } } }

  let(:host_plan) { root_plan(resource('vsphere_host_port_group.tenant["fleet"]', "vsphere_host_port_group", [ "create" ])) }
  let(:network_plan) { root_plan(resource('module.tenant["fleet"].opnsense_interfaces_vlan.this', "opnsense_interfaces_vlan", [ "create" ])) }

  # Each root's own plan, as terraform show gives it in that root's folder.
  def plans(host: host_plan, network: network_plan)
    fake.join("plan_host.json").write(host.to_json)
    fake.join("plan_network.json").write(network.to_json)
  end

  def combined(host: host_plan, network: network_plan) = Runs::CombinedPlan.new("host" => Runs::TerraformPlan.new(host), "network" => Runs::TerraformPlan.new(network))

  def check_runs(change)
    runs = [ { status: "completed", conclusion: "success", head_sha: "b" * 40, event: "pull_request", head_branch: change.branch, head_repository: { full_name: "hostilecity/op-works" } } ]
    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/actions/workflows/infra-ci.yml/runs?head_sha=#{'b' * 40}&branch=#{CGI.escape(change.branch)}&event=pull_request&per_page=100")
      .to_return(status: 200, body: { total_count: 1, workflow_runs: runs }.to_json)
  end

  let!(:merge) do
    stub_request(:put, %r{https://api.github.com/repos/hostilecity/op-works/pulls/42/merge})
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
  end

  before do
    Integration.transaction do
      Integration.for("opnsense").change!(settings: { url: opnsense }, secret: { "key" => opnsense_key, "secret" => opnsense_secret }, actor: operator)
      Integration.for("vsphere_network").change!(settings: { server: "esxi.lan", user: "op-works-net" }, secret: net_password, actor: operator)
    end
    FileUtils.mkdir_p([ fake.join("files/tf-config/projects/network"), fake.join("files/tf-config/projects/host"), fake.join("files/tf-config/generated") ])
    FileUtils.cp(Rails.root.join("../tf-config/generated/tenants.tfvars"), fake.join("files/tf-config/generated/tenants.tfvars"))
    # terraform show answers with the plan of the root it runs in.
    fake.join("terraform").write(fake.join("terraform").read.sub(%{show) cat "#{fake}/plan.json" ;;},
                                                                 %{show) f="#{fake}/plan_$(basename "$PWD").json"; if [ -f "$f" ]; then cat "$f"; else cat "#{fake}/plan.json"; fi ;;}))
    plans
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
  end

  # Change 1 for fleet, proposed and planned: waiting for approval.
  def proposed
    change = TenantRequest.new(project: "fleet", posture: "protected").submit!(actor: operator)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    change.reload
  end

  # Change 1 approved and applied: the tenant waits for its interface.
  def applied
    change = proposed
    check_runs(change)
    answer("head", merge_sha)
    change.approve!(actor: operator, plan_hash: change.plan_hash)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  describe "change 1: the host root, then the network project" do
    it "writes the tenants file and plans both roots, each with its own credentials and no other's, under one fingerprint" do
      change = proposed
      expect(change).to have_attributes(state: "waiting_for_approval", project: "network", kind: "tenant", roots: %w[host network], pr_number: 42,
                                        plan_hash: combined.fingerprint, target_path: "tf-config/generated/tenants.tfvars")
      expect(change.plan_run.summary).to eq("host: 1 to add, 0 to change, 0 to destroy. network: 1 to add, 0 to change, 0 to destroy.")
      expect(tool_calls("git", "add").sole["args"]).to eq([ "add", "--", "tf-config/generated/tenants.tfvars" ])
      host, network = tool_calls("terraform", "plan")
      expect(host["dir"]).to end_with("/repo/tf-config/projects/host")
      expect(host["args"]).to include("-var=vsphere_server=esxi.lan", "-var=vsphere_user=op-works-net")
      expect(host["args"].join(" ")).not_to include("opnsense")
      expect(host["env"]).to include("TF_VAR_vsphere_password" => net_password)
      expect(host["env"].keys.grep(/OPNSENSE|opnsense|cloudflare/i)).to be_empty
      expect(host["env"].values).not_to include(opnsense_key, opnsense_secret)
      expect(network["dir"]).to end_with("/repo/tf-config/projects/network")
      expect(network["args"]).to include("-var=opnsense_url=#{opnsense}")
      expect(network["args"].join(" ")).not_to include("vsphere", "op-works-net")
      expect(network["env"]).to include("TF_VAR_opnsense_api_key" => opnsense_key, "TF_VAR_opnsense_api_secret" => opnsense_secret)
      expect(network["env"].keys).not_to include("TF_VAR_vsphere_password", "TF_VAR_cloudflare_api_token")
      expect(network["env"].values).not_to include(net_password)
      [ host, network ].each { expect(_1["args"].grep(/\A-var-file=/).join).to include("tf-config/generated/tenants.tfvars") }
      expect(lines(change.plan_run).join("\n")).not_to include(net_password, opnsense_secret) # masked
      expect(a_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
        .with { JSON.parse(_1.body)["body"].include?("Planned and applied in `tf-config/projects/host`, then `tf-config/projects/network` (ADR 0021).") }).to have_been_made
    end

    it "merges once, plans both roots on main holding the state lock, and applies the host root first under both roots' locks" do
      allow(Runs::TerraformLock).to receive(:hold).and_call_original
      change = applied
      expect(change).to have_attributes(state: "applied", merge_sha:)
      expect(merge).to have_been_made.once
      expect(tool_calls("terraform", "apply").map { _1["dir"][%r{projects/\w+\z}] }).to eq(%w[projects/host projects/network])
      apply_host, apply_network = tool_calls("terraform", "apply")
      expect(apply_host["env"]).to include("TF_VAR_vsphere_password" => net_password)
      expect(apply_host["env"].values).not_to include(opnsense_key)
      expect(apply_network["env"]).to include("TF_VAR_opnsense_api_key" => opnsense_key)
      expect(apply_network["env"].values).not_to include(net_password)
      expect(Runs::TerraformLock).to have_received(:hold).with("host").ordered
      expect(Runs::TerraformLock).to have_received(:hold).with("network").ordered
      log = lines(change.apply_run).join("\n")
      expect(log).to include("Applied tf-config/projects/host.", "Applied tf-config/projects/network.", "Assigning t_fleet's interface in OPNsense in a run of its own.")
      assign = Run.find_by!(job_type: "tenant_assign")
      expect(assign).to have_attributes(project: "fleet", parameters: { "project" => "fleet", "step" => "assign" }, started_by_id: operator.id)
      expect(Run.where(job_type: "plan")).to be_empty # neither root has instances to refresh
    end

    it "applies nothing when main moved after the approved plans" do
      change = proposed
      check_runs(change)
      answer("head", merge_sha)
      answer("parent", "e" * 40)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", merge_sha:, head_sha: merge_sha)
      expect(lines(change.apply_run).last).to eq("Failed: main moved after the approved plan: nothing was applied, and the new plan waits for approval")
      expect(tool_calls("terraform", "apply")).to be_empty
      expect(Tenant.find_by!(project: "fleet").state).to eq("creating") # merged: kept
    end

    it "applies neither root when one root's merged plan isn't the approved one" do
      change = proposed
      check_runs(change)
      answer("head", merge_sha)
      moved = root_plan(resource('module.tenant["fleet"].opnsense_interfaces_vlan.this', "opnsense_interfaces_vlan", [ "create" ]),
                        resource("opnsense_firewall_alias.extra", "opnsense_firewall_alias", [ "create" ]))
      plans(network: moved)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", plan_hash: combined(network: moved).fingerprint)
      expect(combined(network: moved).fingerprint).not_to eq(combined.fingerprint)
      expect(lines(change.apply_run).last).to include("the merged commit's plan isn't the approved one")
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "refuses a plan that would remove a tenant's port group or OPNsense objects" do
      plans(host: root_plan(resource('vsphere_host_port_group.tenant["fleet"]', "vsphere_host_port_group", [ "create" ]),
                            resource('vsphere_host_port_group.tenant["shadetree"]', "vsphere_host_port_group", %w[delete create])))
      change = proposed
      expect(change).to have_attributes(state: "failed", failure: %(the plan would remove vsphere_host_port_group.tenant["shadetree"] (host), which creating a tenant never does: nothing was changed))
      expect(Tenant.exists?(project: "fleet")).to be(false) # never merged: released
    end

    it "releases the tenant's VLAN and /28 when change 1 is rejected or fails unmerged, never once it's merged" do
      change = proposed
      expect(Tenant.find_by!(project: "fleet")).to have_attributes(change_request_id: change.id, vlan_id: 2701)
      change.reject!(actor: operator)
      expect(Tenant.exists?(project: "fleet")).to be(false)

      answer("push_fails", "")
      failed = proposed
      expect(failed).to have_attributes(state: "failed", plan_again?: false)
      expect(Tenant.exists?(project: "fleet")).to be(false)

      FileUtils.rm(fake.join("push_fails"))
      merged = proposed
      merged.update!(merge_sha:, merged_at: Time.current)
      merged.failed!(from: "waiting_for_approval", message: "stopped")
      expect(Tenant.find_by!(project: "fleet").change_request_id).to eq(merged.id)
    end

    it "keeps the change applied when the assignment can't start" do
      allow_any_instance_of(Tenant).to receive(:start_assignment!).and_raise(ActiveRecord::ConnectionTimeoutError)
      change = applied
      expect(change.state).to eq("applied")
      expect(lines(change.apply_run).last).to eq("Couldn't take the tenant's next step (ConnectionTimeoutError); the tenant's page offers it again.")
      expect(Run.where(job_type: "tenant_assign")).to be_empty
    end
  end

  describe "the assignment (Runs::TenantAssignJob)" do
    let(:tenant) { Tenant.find_by!(project: "fleet") }
    let(:assigned) { { "identifier" => "opt9", "descr" => "t_fleet", "if" => "vlan05", "ipaddr" => "10.27.192.1/28", "lock" => "1" } }
    let(:lan) { { "identifier" => "lan", "descr" => "PROTECTED", "if" => "igb1", "ipaddr" => "10.27.0.1/24", "lock" => "0" } }

    def rows(*rows) = { status: 200, body: { rows: }.to_json }

    def ok(path, answer = { result: "saved" }) = stub_request(:post, "#{opnsense}/api/#{path}").to_return(status: 200, body: answer.to_json)

    before do
      applied
      Run.where(job_type: "tenant_assign").update_all(state: "cancelled") # each example starts its own
      stub_request(:get, "#{opnsense}/api/interfaces/vlan_settings/search_item?current=1&rowCount=-1")
        .to_return(rows({ "if" => "igb1", "tag" => "70", "vlanif" => "vlan0.70" }, { "if" => "igb1", "tag" => "2701", "vlanif" => "vlan05" }))
      stub_request(:get, "#{opnsense}/api/kea/dhcpv4/get").to_return(status: 200, body: { dhcpv4: { general: { interfaces: { lan: { selected: "1" }, opt9: { selected: "0" } } } } }.to_json)
      ok("kea/dhcpv4/set")
      ok("kea/service/reconfigure", status: "ok")
      ok("interfaces/assignment/reconfigure", status: "ok")
    end

    def assign(step = "assign")
      run = tenant.start_assignment!(actor: operator, step:)
      Runs::TenantAssignJob.perform_now(run.id)
      run.reload
    end

    it "assigns the VLAN device as the merged file declares, adds it to Kea, records it and proposes change 2" do
      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan), rows(lan, assigned), rows(lan, assigned))
      add = ok("interfaces/assignment/add_item", result: "saved", uuid: "opt9")
      run = assign
      expect(run).to have_attributes(state: "succeeded", summary: start_with("Assigned t_fleet as opt9; change #"))
      expect(add.with(body: { interface: { if: "vlan05", descr: "t_fleet", enable: "1", type4: "staticv4", ipaddr: "10.27.192.1/28" } }.to_json)).to have_been_made.once
      expect(a_request(:post, "#{opnsense}/api/kea/dhcpv4/set").with(body: { dhcpv4: { general: { interfaces: "lan,opt9" } } }.to_json)).to have_been_made
      expect(tenant.reload).to have_attributes(state: "creating", vlan_device: "vlan05", interface_identifier: "opt9", note: nil)
      change = tenant.assign_change_request
      expect(change).to have_attributes(kind: "tenant", project: "network", tenant_step: "assign", roots: [ "network" ], state: "proposing", title: "Tenant fleet: rules on opt9")
      expect(change.files.first.dig("tenants", "entries").sole).to include("project" => "fleet", "interface" => "opt9", "name" => "t_fleet", "vlan" => 2701)
      expect(Run.where(job_type: "propose").order(:id).last.parameters).to eq("project" => "network", "change_request" => change.id)
      expect(lines(run).join("\n")).to include("Found t_fleet's VLAN device: vlan05 on igb1, tag 2701.")
      expect(lines(run).join("\n")).not_to include(opnsense_secret)
    end

    it "converges on a retry: an assignment already made as asked is kept, and change 2 is proposed once" do
      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan, assigned))
      first = assign
      expect(first.state).to eq("succeeded")
      change = tenant.reload.assign_change_request
      expect(tenant.assignable?).to be(true) # not ready yet: a retry is still allowed
      again = assign
      expect(again.state).to eq("succeeded")
      expect(tenant.reload.assign_change_request).to eq(change)
      expect(ChangeRequest.where(kind: "tenant").count).to eq(2)
      expect(a_request(:post, %r{/assignment/add_item})).not_to have_been_made

      change.update_columns(state: "waiting_for_approval")
      expect(change.reject!(actor: operator)).to be(true) # change 2 rejected: the interface stays, and change 2 can be proposed again
      expect(tenant.reload.interface_identifier).to eq("opt9")
      expect(assign.state).to eq("succeeded")
      expect(tenant.reload.assign_change_request).not_to eq(change)
    end

    it "waits for the owner when OPNsense refuses, then verifies the hand-made assignment and carries on" do
      stub_request(:get, %r{/assignment/search_item}).to_return(status: 403, body: "{}")
      refused = assign
      expect(refused).to have_attributes(state: "failed", failure_reason: "refused")
      expect(lines(refused).last).to include("its user needs Interfaces: Assignments", "t_fleet waits to be assigned by hand")
      expect(tenant.reload).to have_attributes(state: "awaiting_assignment", vlan_device: "vlan05", interface_identifier: nil, note: include("HTTP 403"))
      expect(tenant.assign_change_request).to be_nil

      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan, assigned.merge("ipaddr" => "10.27.192.2/28")))
      wrong = assign("verify")
      expect(wrong).to have_attributes(state: "failed", failure_reason: "refused")
      expect(tenant.reload).to have_attributes(state: "awaiting_assignment", note: "t_fleet isn't assigned as asked: its address is 10.27.192.2/28, not 10.27.192.1/28")

      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan, assigned))
      expect(assign("verify").state).to eq("succeeded")
      expect(tenant.reload).to have_attributes(state: "creating", interface_identifier: "opt9", note: nil)
      expect(tenant.assign_change_request.tenant_step).to eq("assign")
      expect(a_request(:post, %r{/assignment/add_item})).not_to have_been_made
    end

    it "leaves the tenant as it was on an error that may pass, or when the VLAN device isn't there" do
      stub_request(:get, %r{/assignment/search_item}).to_return(status: 502, body: "")
      run = assign
      expect(run).to have_attributes(state: "failed", failure_reason: "error")
      expect(lines(run).last).to eq("Failed: OPNsense answered HTTP 502 for /api/interfaces/assignment/search_item: nothing was assigned by this run; try it again from the tenant's page")
      expect(tenant.reload).to have_attributes(state: "creating", note: nil)

      stub_request(:get, "#{opnsense}/api/interfaces/vlan_settings/search_item?current=1&rowCount=-1").to_return(rows)
      missing = assign
      expect(lines(missing).last).to eq("Failed: OPNsense has no VLAN device on igb1 tagged 2701: apply change ##{tenant.change_request_id} again (Plan again) before the interface can be assigned")
      expect(tenant.reload.state).to eq("creating")
    end

    it "starts only after change 1 is applied, one at a time, and verifies only what waits for the owner" do
      expect(tenant.start_assignment!(actor: operator, step: "verify")).to be_nil # nothing refused yet
      run = tenant.start_assignment!(actor: operator)
      expect(run).to be_a(Run)
      expect(tenant.start_assignment!(actor: operator)).to be_nil # one is queued
      run.update_columns(state: "cancelled")
      expect { tenant.start_assignment!(actor: operator, step: "unassign") }.to raise_error(ArgumentError)
      tenant.change_request.update_columns(state: "applying")
      expect(tenant.start_assignment!(actor: operator)).to be_nil
      tenant.change_request.update_columns(state: "applied")
      tenant.update!(state: "ready")
      expect(tenant.start_assignment!(actor: operator)).to be_nil
      expect { tenant.propose_assigned!(actor: operator) }.to raise_error(ArgumentError, "fleet's interface isn't assigned yet")
    end

    it "refuses a run for a tenant not waiting for it, or a check OPNsense never refused" do
      run = Runs.start!(job_type: "tenant_assign", parameters: { project: "shadetree", step: "assign" }, actor: operator)
      Runs::TenantAssignJob.perform_now(run.id)
      expect(lines(run.reload).last).to eq("Failed: shadetree has no tenant waiting for its interface")
      check = Runs.start!(job_type: "tenant_assign", parameters: { project: "fleet", step: "verify" }, actor: operator)
      Runs::TenantAssignJob.perform_now(check.id)
      expect(lines(check.reload).last).to eq("Failed: fleet's interface isn't waiting for a check: OPNsense didn't refuse it")
    end

    it "fails before calling OPNsense when its integration isn't set up or its credential can't be opened" do
      run = tenant.start_assignment!(actor: operator)
      allow_any_instance_of(Integration).to receive(:credential).and_raise(CredentialBox::Unreadable)
      Runs::TenantAssignJob.perform_now(run.id)
      expect(lines(run.reload).last).to eq("Failed: OPNsense's saved credential can't be opened by this worker: save it again in Settings, Integrations")
      Integration.for("opnsense").delete
      other = tenant.start_assignment!(actor: operator)
      Runs::TenantAssignJob.perform_now(other.id)
      expect(lines(other.reload).last).to eq("Failed: OPNsense isn't set up in Settings, Integrations")
      expect(a_request(:any, /opnsense\.lan/)).not_to have_been_made
    end
  end

  describe "change 2: the network project alone" do
    it "plans and applies only the network project, then the tenant is ready" do
      applied
      tenant = Tenant.find_by!(project: "fleet")
      tenant.assigned!(device: "vlan05", identifier: "opt9")
      FileUtils.rm(fake.join("calls"))
      answer("head", main_sha)
      change = tenant.propose_assigned!(actor: operator)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", plan_hash: Runs::TerraformPlan.new(network_plan).fingerprint)
      expect(tool_calls("terraform", "plan").map { _1["dir"][%r{projects/\w+\z}] }).to eq([ "projects/network" ])
      check_runs(change)
      answer("head", merge_sha)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload.state).to eq("applied")
      expect(tool_calls("terraform", "apply").map { _1["dir"][%r{projects/\w+\z}] }).to eq([ "projects/network" ])
      expect(tool_calls("terraform").flat_map { _1["env"].values }).not_to include(net_password)
      expect(tenant.reload).to have_attributes(state: "ready", note: nil)
      expect(lines(change.apply_run).last).to eq("Tenant fleet is ready.")
    end
  end
end

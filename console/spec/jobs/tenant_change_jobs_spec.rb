require "rails_helper"

# A tenant's creation (ACCESS-SEGMENTS, TENANT-CREATE, ADR 0021 section 5, ADR 0023 point 3): change 1 plans and applies
# the host root, the network project and the tenant's own new root (no changes) under one approval, the worker assigns
# the interface in OPNsense, and change 2 adds the rest.
RSpec.describe "Tenant change jobs" do
  include_context "terraform stand-ins"

  let(:net_password) { "net-#{'n' * 20}" }
  let(:opnsense_key) { "k" * 20 }
  let(:opnsense_secret) { "s" * 40 }
  let(:merge_sha) { "c" * 40 }
  let(:opnsense) { "https://opnsense.lan" }

  def resource(address, type, actions) = { "address" => address, "mode" => "managed", "type" => type, "change" => { "actions" => actions, "before" => nil, "after" => { "name" => address } } }

  def root_plan(*changes) = { "format_version" => "1.2", "resource_changes" => changes, "configuration" => { "root_module" => {} }, "prior_state" => { "values" => { "root_module" => { "child_modules" => [] } } } }

  let(:host_plan) { root_plan(resource('vsphere_host_port_group.tenant["fleet/protected"]', "vsphere_host_port_group", [ "create" ])) }
  let(:network_plan) { root_plan(resource('module.tenant["fleet/protected"].opnsense_interfaces_vlan.this', "opnsense_interfaces_vlan", [ "create" ])) }

  # Each root's own plan, as terraform show gives it in that root's folder: the new tenant's root (tf-config/tenants/fleet)
  # plans no changes.
  def plans(host: host_plan, network: network_plan, own: root_plan)
    fake.join("plan_host.json").write(host.to_json)
    fake.join("plan_network.json").write(network.to_json)
    fake.join("plan_fleet.json").write(own.to_json)
  end

  def combined(host: host_plan, network: network_plan, own: root_plan)
    Runs::CombinedPlan.new("fleet" => Runs::TerraformPlan.new(own), "host" => Runs::TerraformPlan.new(host), "network" => Runs::TerraformPlan.new(network))
  end

  ROOT = %r{(?:projects|tenants)/\w+\z}

  # Main as the merge leaves it: the change's files, which the clone on main then holds.
  def on_main(change)
    change.file_operations.each do |operation, file|
      next unless operation == :write

      FileUtils.mkdir_p(fake.join("files", File.dirname(file.path)))
      fake.join("files", file.path).write(file.content)
    end
  end

  # Infra CI passed on the pull request, and main holds its files once it's merged.
  def check_runs(change)
    on_main(change)
    stub_ci(ci_passed, branch: change.branch)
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
    fake.join("files/tf-config/generated/tenants.tfvars").write(Generated::TenantsFile.for([]).content) # main's, with no new tenant yet
    # terraform show answers with the plan of the root it runs in, and apply fails in a root that has apply_fails_<root>.
    fake.join("terraform").write(fake.join("terraform").read
      .sub(%{show) cat "#{fake}/plan.json" ;;}, %{show) f="#{fake}/plan_$(basename "$PWD").json"; if [ -f "$f" ]; then cat "$f"; else cat "#{fake}/plan.json"; fi ;;})
      .sub(%{apply) [ -f "#{fake}/apply_fails" ] && exit 1;}, %{apply) [ -f "#{fake}/apply_fails_$(basename "$PWD")" ] && exit 1;}))
    plans
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
  end

  # Change 1 for a new tenant fleet, beside the legacy tenant fleet (ADR 0023 point 7), proposed and planned: waiting for
  # approval.
  def proposed
    change = TenantRequest.new(name: "fleet", postures: %w[protected]).submit!(actor: operator)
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

  describe "change 1: the tenant's own root, then the host root and the network project" do
    it "writes the tenants file and the new root, and plans all three roots, each with its own credentials and no other's, under one fingerprint" do
      change = proposed
      expect(change).to have_attributes(state: "waiting_for_approval", root: "network", kind: "tenant", roots: %w[fleet host network], pr_number: 42,
                                        plan_hash: combined.fingerprint, target_path: "tf-config/generated/tenants.tfvars")
      expect(change.plan_run.summary).to eq("fleet: No changes. host: 1 to add, 0 to change, 0 to destroy. network: 1 to add, 0 to change, 0 to destroy.")
      expect(tool_calls("git", "add").sole["args"]).to eq([ "add", "--", "tf-config/generated/tenants.tfvars", "tf-config/tenants/fleet/backend.tf",
                                                            "tf-config/tenants/fleet/providers.tf", "tf-config/tenants/fleet/variables.tf",
                                                            "tf-config/tenants/fleet/.terraform.lock.hcl" ])
      own, host, network = tool_calls("terraform", "plan")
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
      # The new root: the VM account and Cloudflare's token, never OPNsense's key or op-works-net, and the tenants file for
      # its port group.
      expect(own["dir"]).to end_with("/roots/fleet/repo/tf-config/tenants/fleet")
      expect(own["args"]).to include("-var=vsphere_server=esxi.lan", "-var=vsphere_user=svc-console")
      expect(own["env"]).to include("TF_VAR_vsphere_password" => "vsphere-#{'p' * 20}", "TF_VAR_cloudflare_api_token" => "cf-token-#{'c' * 30}")
      expect(own["env"].values).not_to include(net_password, opnsense_key, opnsense_secret)
      expect(own["args"].join(" ")).not_to include("opnsense", "op-works-net")
      [ host, network, own ].each { expect(_1["args"].grep(/\A-var-file=/).join).to include("tf-config/generated/tenants.tfvars") }
      # The root's files are the console's own, with the bucket the integration names.
      written = own["dir"].delete_suffix("/repo/tf-config/tenants/fleet")
      expect(Generated::TenantRoot.files(tenant: "fleet", bucket: "tf-state-example").map(&:path))
        .to eq(change.paths.drop(1))
      expect(change.file_operations.drop(1).map { _1.last.content }.join).to include(%(prefix = "tenants/fleet"), %(bucket = "tf-state-example"), %(var.tenants["fleet/protected"]))
      expect(written).to end_with("/roots/fleet")
      # Each root in a directory of its own, so neither root's tree holds the other's saved plan.
      expect(host["dir"]).to end_with("/roots/host/repo/tf-config/projects/host")
      expect(network["dir"]).to end_with("/roots/network/repo/tf-config/projects/network")
      expect(host["env"]["HOME"]).to end_with("/roots/host/home")
      expect(network["env"]["TF_CLI_CONFIG_FILE"]).to end_with("/roots/network/terraformrc")
      expect(lines(change.plan_run).join("\n")).not_to include(net_password, opnsense_secret) # masked
      expect(a_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
        .with { JSON.parse(_1.body)["body"].include?("Planned and applied in `tf-config/tenants/fleet`, then `tf-config/projects/host`, then `tf-config/projects/network` (ADR 0021, ADR 0023). " \
                                                      "The tenant's own root must plan no changes; its apply writes its first, empty state.") }).to have_been_made
      # A new fleet beside the legacy one: two tenants, and only the new one has network objects (ADR 0023 point 7).
      expect(Tenant.where(name: "fleet").order(:legacy).pluck(:key, :vlan_id)).to eq([ [ "fleet", 2701 ], [ "legacy/fleet", nil ] ])
    end

    it "refuses a new root whose plan changes anything, or whose state holds a resource, and a root folder already on main" do
      plans(own: root_plan(resource("module.x.vsphere_virtual_machine.this", "vsphere_virtual_machine", [ "create" ])))
      expect(proposed).to have_attributes(state: "failed", failure: "tenant fleet's own root must plan no changes, but its plan would change module.x.vsphere_virtual_machine.this (create): nothing was changed")
      held = root_plan.merge("prior_state" => { "values" => { "root_module" => { "resources" => [ { "address" => "data.vsphere_datacenter.dc", "mode" => "data" } ],
                                                                                   "child_modules" => [ { "resources" => [ { "address" => "module.x.cloudflare_record.this[0]", "mode" => "managed" } ] } ] } } })
      plans(own: held)
      expect(proposed).to have_attributes(state: "failed", failure: "tenant fleet's own root must plan no changes, but its plan finds module.x.cloudflare_record.this[0] in its state: nothing was changed")
      plans
      FileUtils.mkdir_p(fake.join("files/tf-config/tenants/fleet"))
      fake.join("files/tf-config/tenants/fleet/README.md").write("left by hand\n")
      FileUtils.rm(fake.join("calls"))
      expect(proposed).to have_attributes(state: "failed", failure: "tf-config/tenants/fleet/ is already on main: remove it in a reviewed pull request first, then create the tenant again")
      expect(tool_calls("git", "push")).to be_empty
      FileUtils.rm_r(fake.join("files/tf-config/tenants/fleet"))
      fake.join("files/#{Generated::DeployKeyFile.path_for('fleet')}").tap { _1.dirname.mkpath }.write("a former tenant's\n")
      expect(proposed).to have_attributes(state: "failed", failure: "tf-config/generated/ssh_keys/fleet.tfvars is already on main: remove it in a reviewed pull request first")
      expect(Tenant.exists?(key: "fleet")).to be(false) # never merged: released
    end

    it "merges once, plans the three roots on main holding the state lock, and applies them in order under their locks, its own root first; the root is written" do
      allow(Runs::TerraformLock).to receive(:hold).and_call_original
      change = applied
      expect(change).to have_attributes(state: "applied", merge_sha:)
      expect(merge).to have_been_made.once
      expect(tool_calls("terraform", "apply").map { _1["dir"][ROOT] }).to eq(%w[tenants/fleet projects/host projects/network])
      apply_own, apply_host, apply_network = tool_calls("terraform", "apply")
      expect(apply_own["env"]).to include("TF_VAR_cloudflare_api_token" => "cf-token-#{'c' * 30}")
      expect(apply_own["env"].values).not_to include(opnsense_key, net_password)
      expect(Tenant.find_by!(key: "fleet")).to have_attributes(root_written: true, state: "creating")
      expect(lines(change.apply_run)).to include("Applied tf-config/tenants/fleet.", "Tenant fleet's root tf-config/tenants/fleet is written, with its first, empty state.")
      expect(apply_host["env"]).to include("TF_VAR_vsphere_password" => net_password)
      expect(apply_host["env"].values).not_to include(opnsense_key)
      expect(apply_network["env"]).to include("TF_VAR_opnsense_api_key" => opnsense_key)
      expect(apply_network["env"].values).not_to include(net_password)
      expect(Runs::TerraformLock).to have_received(:hold).with("fleet").ordered
      expect(Runs::TerraformLock).to have_received(:hold).with("host").ordered
      expect(Runs::TerraformLock).to have_received(:hold).with("network").ordered
      log = lines(change.apply_run).join("\n")
      expect(log).to include("Applied tf-config/projects/host.", "Applied tf-config/projects/network.", "Assigning t_fleet_protected's interface in OPNsense in a run of its own.")
      assign = Run.find_by!(job_type: "tenant_assign")
      expect(assign).to have_attributes(root: "fleet", parameters: { "tenant" => "fleet", "step" => "assign" }, started_by_id: operator.id)
      expect(Run.where(job_type: "plan")).to be_empty # neither root has instances to refresh
    end

    it "applies nothing when main moved after the approved plans and changed one of its roots" do
      change = proposed
      check_runs(change)
      answer("head", merge_sha)
      answer("parent", "e" * 40)
      answer("diff", "tf-config/projects/host/main.tf")
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", merge_sha:, head_sha: merge_sha)
      expect(lines(change.apply_run).last).to eq("Failed: main moved after the approved plan: nothing was applied, and the new plan waits for approval")
      expect(tool_calls("terraform", "apply")).to be_empty
      expect(Tenant.find_by!(key: "fleet").state).to eq("creating") # merged: kept
    end

    it "goes on when main moved after the approved plans, with every root's plan the approved one" do
      change = proposed
      check_runs(change)
      answer("head", merge_sha)
      answer("parent", "e" * 40)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload.state).to eq("applied")
      expect(lines(change.apply_run).join("\n")).to include("Its new plan is the one that was approved, so the change goes on.")
    end

    it "applies neither root when one root's merged plan isn't the approved one" do
      change = proposed
      check_runs(change)
      answer("head", merge_sha)
      moved = root_plan(resource('module.tenant["fleet/protected"].opnsense_interfaces_vlan.this', "opnsense_interfaces_vlan", [ "create" ]),
                        resource("opnsense_firewall_alias.extra", "opnsense_firewall_alias", [ "create" ]))
      plans(network: moved)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", plan_hash: combined(network: moved).fingerprint)
      expect(combined(network: moved).fingerprint).not_to eq(combined.fingerprint)
      expect(lines(change.apply_run).last).to include("the merged commit's plan isn't the approved one")
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "refuses a first change whose host plan touches more than port groups, or that updates a tenant's objects" do
      plans(host: root_plan(resource('vsphere_host_port_group.tenant["fleet/protected"]', "vsphere_host_port_group", [ "create" ]),
                            resource("vsphere_host_virtual_switch.extra", "vsphere_host_virtual_switch", [ "create" ])))
      expect(proposed).to have_attributes(state: "failed", failure: start_with("the plan would change vsphere_host_virtual_switch.extra (host, create)"))
      plans(network: root_plan(resource('module.tenant["fleet/protected"].opnsense_interfaces_vlan.this', "opnsense_interfaces_vlan", [ "create" ]),
                               resource('module.tenant["shadetree"].opnsense_firewall_filter.last[0]', "opnsense_firewall_filter", [ "update" ]),
                               resource('module.tenant["old"].opnsense_firewall_alias.net[0]', "opnsense_firewall_alias", [ "forget" ])))
      expect(proposed).to have_attributes(state: "failed", failure: %(the plan would change module.tenant["shadetree"].opnsense_firewall_filter.last[0] (network, update), which creating a tenant never does: nothing was changed))
    end

    it "refuses a plan that would remove a tenant's port group or OPNsense objects" do
      plans(host: root_plan(resource('vsphere_host_port_group.tenant["fleet/protected"]', "vsphere_host_port_group", [ "create" ]),
                            resource('vsphere_host_port_group.tenant["shadetree"]', "vsphere_host_port_group", %w[delete create])))
      change = proposed
      expect(change).to have_attributes(state: "failed", failure: %(the plan would remove vsphere_host_port_group.tenant["shadetree"] (host), which creating a tenant never does: nothing was changed))
      expect(Tenant.exists?(key: "fleet")).to be(false) # never merged: released
    end

    it "releases the tenant's VLAN and /28 when change 1 is rejected or fails unmerged, never once it's merged" do
      change = proposed
      expect(Tenant.find_by!(key: "fleet")).to have_attributes(change_request_id: change.id, vlan_id: 2701)
      change.reject!(actor: operator)
      expect(Tenant.exists?(key: "fleet")).to be(false)

      answer("push_fails", "")
      failed = proposed
      expect(failed).to have_attributes(state: "failed", plan_again?: false)
      expect(Tenant.exists?(key: "fleet")).to be(false)

      FileUtils.rm(fake.join("push_fails"))
      merged = proposed
      merged.update!(merge_sha:, merged_at: Time.current)
      merged.failed!(from: "waiting_for_approval", message: "stopped")
      expect(Tenant.find_by!(key: "fleet").change_request_id).to eq(merged.id)
    end

    it "keeps the row when the host root applied and the network project failed, and Plan again plans both roots" do
      answer("apply_fails_network", "")
      change = applied
      expect(change).to have_attributes(state: "failed", merge_sha:, plan_again?: true, failure: include("exited with status 1"))
      expect(tool_calls("terraform", "apply").map { _1["dir"][ROOT] }).to eq(%w[tenants/fleet projects/host projects/network])
      expect(Tenant.find_by!(key: "fleet")).to have_attributes(state: "creating", change_request_id: change.id, root_written: false, root_on_main?: true)
      expect(Run.where(job_type: "tenant_assign")).to be_empty

      FileUtils.rm([ fake.join("apply_fails_network"), fake.join("calls") ])
      plans(host: root_plan) # the port group exists now
      expect(change.plan_again!(actor: operator)).to be(true)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: merge_sha, plan_hash: combined(host: root_plan).fingerprint)
      expect(tool_calls("terraform", "plan").map { _1["dir"][ROOT] }).to eq(%w[tenants/fleet projects/host projects/network])
      expect(Tenant.find_by!(key: "fleet").change_request_id).to eq(change.id)
    end

    # Review of #246: the new root applies first, so a first run whose state account can't write tenants/ stops before
    # anything is made in ESXi or OPNsense.
    it "stops at the new root's apply with nothing made in the host root or the network project" do
      answer("apply_fails_fleet", "")
      change = applied
      expect(change).to have_attributes(state: "failed", merge_sha:, plan_again?: true)
      expect(tool_calls("terraform", "apply").map { _1["dir"][ROOT] }).to eq(%w[tenants/fleet])
      expect(Tenant.find_by!(key: "fleet")).to have_attributes(state: "creating", root_written: false, root_on_main?: true)
      expect(Run.where(job_type: "tenant_assign")).to be_empty
    end

    it "fails as locked, applying nothing, while another apply holds either root" do
      change = proposed
      check_runs(change)
      answer("head", merge_sha)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      params = ActiveRecord::Base.connection.raw_connection.conninfo_hash.slice(:host, :port, :dbname, :user, :password).compact
      other = PG.connect(**params)
      other.exec_params("SELECT pg_advisory_lock(hashtext($1))", [ "terraform:tf-config/projects/network" ])
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.apply_run.reload).to have_attributes(state: "failed", failure_reason: "locked")
      expect(lines(change.apply_run).last).to eq("Failed: another apply holds the tf-config/projects/network Terraform root")
      expect(tool_calls("terraform", "apply")).to be_empty
      expect(change.reload).to have_attributes(state: "failed", merge_sha:, plan_again?: true)
    ensure
      other&.close
    end

    it "records a step for each root, then the assignment (CHANGE-STEPS)", :records_steps do
      change = applied
      expect(steps_of(change)).to eq([ "final_checks done", "prepare_tenant done", "host_network done", "firewall_network done", "assign_interface follows" ])
      expect(change.steps.last.run).to eq(Run.find_by!(job_type: "tenant_assign"))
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
    let(:tenant) { Tenant.find_by!(key: "fleet") }
    let(:assigned) { { "identifier" => "opt9", "descr" => "t_fleet_protected", "if" => "vlan05", "ipaddr" => "10.27.192.1/28", "lock" => "1" } }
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
      expect(run).to have_attributes(state: "succeeded", summary: start_with("Assigned t_fleet_protected as opt9; change #"))
      expect(add.with(body: { interface: { if: "vlan05", descr: "t_fleet_protected", enable: "1", type4: "staticv4", ipaddr: "10.27.192.1/28" } }.to_json)).to have_been_made.once
      expect(a_request(:post, "#{opnsense}/api/kea/dhcpv4/set").with(body: { dhcpv4: { general: { interfaces: "lan,opt9" } } }.to_json)).to have_been_made
      expect(tenant.reload).to have_attributes(state: "creating", vlan_device: "vlan05", interface_identifier: "opt9", note: nil)
      change = tenant.assign_change_request
      expect(change).to have_attributes(kind: "tenant", root: "network", tenant_step: "assign", roots: [ "network" ], state: "proposing", title: "Tenant fleet: rules on opt9")
      expect(change.files.first.dig("tenants", "entries").sole).to include("tenant" => "fleet", "interface" => "opt9", "name" => "t_fleet_protected", "vlan" => 2701)
      expect(Run.where(job_type: "propose").order(:id).last.parameters).to eq("root" => "network", "change_request" => change.id)
      expect(lines(run).join("\n")).to include("Found t_fleet_protected's VLAN device: vlan05 on igb1, tag 2701.")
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

    def verify(interface = "opt9")
      run = tenant.start_assignment!(actor: operator, step: "verify", interface:)
      Runs::TenantAssignJob.perform_now(run.id)
      run.reload
    end

    def overview(*rows) = stub_request(:get, "#{opnsense}/api/interfaces/overview/interfaces_info?current=1&rowCount=-1").to_return(rows(*rows))

    it "waits for the owner when the key can't assign, and takes the owner's identifier when it can't read interfaces either, saying so" do
      stub_request(:get, %r{/assignment/search_item}).to_return(status: 403, body: "{}") # through verify too
      stub_request(:get, %r{/overview/interfaces_info}).to_return(status: 403, body: "{}")
      refused = assign
      expect(refused).to have_attributes(state: "failed", failure_reason: "refused")
      expect(lines(refused).last).to include("its user needs Interfaces: Assignments", "t_fleet_protected waits to be assigned by hand")
      expect(tenant.reload).to have_attributes(state: "awaiting_assignment", vlan_device: "vlan05", interface_identifier: nil,
                                               note: "OPNsense refused the key for /api/interfaces/assignment/search_item (HTTP 403): its user needs Interfaces: Assignments")
      expect(tenant.assign_change_request).to be_nil

      checked = verify
      expect(checked.state).to eq("succeeded")
      expect(lines(checked).join("\n")).to include("OPNsense's key can't read the interface to check it", "taking opt9 as entered")
      expect(tenant.reload).to have_attributes(state: "creating", interface_identifier: "opt9", vlan_device: "vlan05",
                                               note: "opt9 as entered by hand: the key couldn't read OPNsense's interfaces to check it, or that Kea serves it.")
      expect(tenant.assign_change_request.tenant_step).to eq("assign")
      expect(a_request(:post, /opnsense\.lan/)).not_to have_been_made # never a write on this path, Kea's included
      expect(a_request(:get, %r{/kea/})).not_to have_been_made
    end

    it "checks the owner's assignment through the interfaces overview, or the assignments when it can read them" do
      stub_request(:get, %r{/assignment/search_item}).to_return(status: 404, body: "")
      assign
      expect(tenant.reload.state).to eq("awaiting_assignment")
      overview({ "identifier" => "opt9", "description" => "t_fleet_protected", "ipv4" => [ { "ipaddr" => "10.27.192.2", "subnetbits" => 28 } ] })
      wrong = verify
      expect(wrong).to have_attributes(state: "failed", failure_reason: "refused")
      expect(tenant.reload).to have_attributes(state: "awaiting_assignment", note: "t_fleet_protected isn't assigned as asked: opt9's address is 10.27.192.2/28, not 10.27.192.1/28.")
      overview({ "identifier" => "opt8", "description" => "x" })
      expect(lines(verify).last).to eq("Failed: t_fleet_protected isn't assigned as asked: OPNsense lists no interface opt9")
      overview({ "identifier" => "opt9", "description" => "t_fleet_protected", "ipv4" => [ { "ipaddr" => "10.27.192.1", "subnetbits" => 28 } ] })
      expect(verify.state).to eq("succeeded")
      expect(tenant.reload).to have_attributes(state: "creating", interface_identifier: "opt9", note: nil)

      tenant.write_rail!(tenant.rail, state: "awaiting_assignment", interface_identifier: nil)
      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan, assigned.merge("ipaddr" => "10.27.192.2/28")))
      expect(lines(verify("opt7")).last).to eq("Failed: t_fleet_protected isn't assigned as asked: it's opt9, not opt7 and its address is 10.27.192.2/28, not 10.27.192.1/28")
      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan))
      expect(lines(verify).last).to eq("Failed: t_fleet_protected isn't assigned as asked: no interface is described t_fleet_protected")
      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan, assigned))
      expect(verify.state).to eq("succeeded")
      expect(a_request(:post, /opnsense\.lan/)).not_to have_been_made
    end

    it "tries again plainly once the owner has granted the privilege" do
      stub_request(:get, %r{/assignment/search_item}).to_return(status: 403, body: "{}")
      assign
      expect(tenant.reload.state).to eq("awaiting_assignment")
      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan), rows(lan, assigned), rows(lan, assigned))
      ok("interfaces/assignment/add_item", result: "saved", uuid: "opt9")
      expect(assign.state).to eq("succeeded")
      expect(tenant.reload).to have_attributes(state: "creating", interface_identifier: "opt9", note: nil)
    end

    it "says the interface is assigned when only Kea refuses, and waits for that hand step alone" do
      stub_request(:get, %r{/assignment/search_item}).to_return(rows(lan), rows(lan, assigned), rows(lan, assigned))
      ok("interfaces/assignment/add_item", result: "saved", uuid: "opt9")
      stub_request(:get, "#{opnsense}/api/kea/dhcpv4/get").to_return(status: 403, body: "{}")
      run = assign
      expect(run).to have_attributes(state: "failed", failure_reason: "refused")
      expect(lines(run).last).to include("t_fleet_protected is assigned as opt9, but isn't in Kea's interfaces yet: add it there by hand", "then confirm opt9")
      expect(lines(run).last).not_to include("waits to be assigned by hand")
      expect(tenant.reload).to have_attributes(state: "awaiting_assignment", vlan_device: "vlan05", interface_identifier: nil, note: include("/api/kea/dhcpv4/get (HTTP 403)"))
    end

    it "leaves the tenant as it was on an error that may pass, or when the VLAN device isn't listed after a few looks" do
      stub_request(:get, %r{/assignment/search_item}).to_return(status: 502, body: "")
      run = assign
      expect(run).to have_attributes(state: "failed", failure_reason: "error")
      expect(lines(run).last).to eq("Failed: OPNsense answered HTTP 502 for /api/interfaces/assignment/search_item: nothing was assigned by this run; try it again from the tenant's page")
      expect(tenant.reload).to have_attributes(state: "creating", note: nil)

      waits = []
      allow_any_instance_of(Runs::TenantAssignJob).to receive(:pause) { |_, seconds| waits << seconds }
      vlans = stub_request(:get, "#{opnsense}/api/interfaces/vlan_settings/search_item?current=1&rowCount=-1").to_return(rows({ "parent" => "igb1", "vlan" => "2701", "device" => "vlan05" }))
      missing = assign
      expect(missing).to have_attributes(state: "failed", failure_reason: "error")
      expect(vlans).to have_been_requested.times(5) # once in the 502 run above, then four looks
      expect(waits).to eq([ 10.seconds, 30.seconds, 60.seconds ])
      expect(lines(missing).join("\n")).to include("OPNsense's VLAN rows had the keys device, parent, vlan; the console reads if, tag, vlanif.")
      expect(lines(missing).last).to eq("Failed: OPNsense lists no VLAN device on igb1 tagged 2701: check Interfaces, Devices, VLAN in OPNsense. If it's missing, apply the network " \
                                        "project (tf-config/bin/tf network apply), then Try again from the tenant's page")
      expect(tenant.reload.state).to eq("creating")
      stub_request(:get, "#{opnsense}/api/interfaces/vlan_settings/search_item?current=1&rowCount=-1").to_return(status: 403, body: "{}")
      expect(lines(assign).last).to include("waits to be assigned by hand")
      expect(tenant.reload.state).to eq("awaiting_assignment")
    end

    it "starts only after change 1 is applied, one at a time, and verifies only what waits for the owner, with an optN" do
      expect(tenant.start_assignment!(actor: operator, step: "verify", interface: "opt9")).to be_nil # nothing refused yet
      run = tenant.start_assignment!(actor: operator)
      expect(run).to be_a(Run)
      expect(tenant.start_assignment!(actor: operator)).to be_nil # one is queued
      run.update_columns(state: "cancelled")
      expect { tenant.start_assignment!(actor: operator, step: "unassign") }.to raise_error(ArgumentError)
      tenant.write_rail!(tenant.rail, state: "awaiting_assignment")
      expect { tenant.start_assignment!(actor: operator, step: "verify", interface: "lan") }.to raise_error(Runs::Refused, /interface must be the identifier OPNsense gave/)
      expect { tenant.start_assignment!(actor: operator, step: "verify") }.to raise_error(Runs::Refused)
      tenant.change_request.update_columns(state: "applying")
      expect(tenant.start_assignment!(actor: operator)).to be_nil
      tenant.change_request.update_columns(state: "applied")
      tenant.write_rail!(tenant.rail, state: "ready")
      expect(tenant.start_assignment!(actor: operator)).to be_nil
      expect { tenant.propose_assigned!(actor: operator) }.to raise_error(ArgumentError, "fleet's interface isn't assigned yet")
    end

    it "refuses a run for a tenant not waiting for it, being deleted, or a check OPNsense never refused" do
      run = Runs.start!(job_type: "tenant_assign", parameters: { tenant: "legacy/shadetree", step: "assign" }, actor: operator)
      Runs::TenantAssignJob.perform_now(run.id)
      expect(lines(run.reload).last).to eq("Failed: shadetree (Legacy) has no tenant waiting for its interface")
      check = Runs.start!(job_type: "tenant_assign", parameters: { tenant: "fleet", step: "verify", interface: "opt9" }, actor: operator)
      Runs::TenantAssignJob.perform_now(check.id)
      expect(lines(check.reload).last).to eq("Failed: fleet's interface isn't waiting for a check: OPNsense didn't refuse it")
      tenant.delete_rails!
      deleting = Runs.start!(job_type: "tenant_assign", parameters: { tenant: "fleet", step: "assign" }, actor: operator)
      Runs::TenantAssignJob.perform_now(deleting.id)
      expect(lines(deleting.reload).last).to eq("Failed: fleet has no tenant waiting for its interface")
      expect(a_request(:any, /opnsense\.lan/)).not_to have_been_made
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
    it "makes the tenant ready only for its own change 2, with its interface recorded" do
      applied
      tenant = Tenant.find_by!(key: "fleet")
      tenant.assigned!(device: "vlan05", identifier: "opt9")
      change = tenant.propose_assigned!(actor: operator)
      change.update_columns(state: "applied")
      run = Run.where(job_type: "propose").order(:id).last
      step = -> { Runs::ApplyJob.new.send(:tenant_next, change.reload, run, RunLog.new(run)) }
      tenant.rails.sole.update_columns(assign_change_request_id: nil)
      step.()
      expect(tenant.reload.state).to eq("creating")
      tenant.rails.sole.update_columns(assign_change_request_id: change.id, interface_identifier: nil)
      step.()
      expect(tenant.reload.state).to eq("creating")
      tenant.rails.sole.update_columns(interface_identifier: "opt9")
      step.()
      expect(tenant.reload.state).to eq("ready")
    end

    it "plans and applies only the network project, then the tenant is ready" do
      applied
      tenant = Tenant.find_by!(key: "fleet")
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
  it "records the second change's one step (CHANGE-STEPS)", :records_steps do
    applied
    tenant = Tenant.find_by!(key: "fleet")
    tenant.assigned!(device: "vlan05", identifier: "opt9")
    answer("head", main_sha)
    change = tenant.propose_assigned!(actor: operator)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    check_runs(change.reload)
    answer("head", merge_sha)
    change.approve!(actor: operator, plan_hash: change.plan_hash)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    expect(steps_of(change)).to eq([ "final_checks done", "tenant_rules done" ])
  end

  # Write its root (TENANT-CREATE, ADR 0023 point 7): a tenant made before TENANT-CREATE, or mapped by TENANT-RENAME, gets
  # its root in a change of its own, which plans and applies that root alone, with no changes.
  describe "Write its root" do
    let!(:tenant) { new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9") }

    it "writes the three files, plans only the tenant's root with the VM account, applies it, and the root is written" do
      allow(Runs::TerraformLock).to receive(:hold).and_call_original
      change = TenantRootRequest.new(tenant:).submit!(actor: operator)
      expect(change).to have_attributes(kind: "tenant", tenant_step: "root", tenant_key: "fleet", root: "network", roots: [ "fleet" ], title: "Write tenant fleet's root",
                                        target_path: "tf-config/tenants/fleet/backend.tf", paths: Generated::TenantRoot.paths("fleet"))
      expect(tenant.reload.root_change_request).to eq(change)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", plan_hash: Runs::TerraformPlan.new(root_plan).fingerprint)
      own = tool_calls("terraform", "plan").sole
      expect(own["dir"]).to end_with("/repo/tf-config/tenants/fleet")
      expect(own["env"]).to include("TF_VAR_vsphere_password" => "vsphere-#{'p' * 20}")
      expect(own["env"].values).not_to include(net_password, opnsense_key)
      expect(ChangeRequest.for_tenant("fleet", [])).to include(change)
      expect(TenantRootRequest.new(tenant:).refusal).to eq("Change ##{change.id} is writing tenant fleet's root: approve it, or Plan again it, from its page.")

      check_runs(change)
      answer("head", merge_sha)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload.state).to eq("applied")
      expect(tool_calls("terraform", "apply").map { _1["dir"][ROOT] }).to eq([ "tenants/fleet" ])
      expect(Runs::TerraformLock).to have_received(:hold).with("fleet")
      expect(tenant.reload).to have_attributes(root_written: true, state: "ready")
      expect(lines(change.apply_run).last).to eq("Tenant fleet's root tf-config/tenants/fleet is written, with its first, empty state.")
      expect(Run.where(job_type: "tenant_assign")).to be_empty
      expect(VmRequest.refusal(tenant)).to be_nil
    end

    it "refuses a plan that changes anything in the root, and a root folder already on main" do
      plans(own: root_plan(resource("module.x.vsphere_virtual_machine.this", "vsphere_virtual_machine", [ "create" ])))
      change = TenantRootRequest.new(tenant:).submit!(actor: operator)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
      expect(change.reload.failure).to start_with("tenant fleet's own root must plan no changes")
      expect(tenant.reload.root_written).to be(false)

      plans
      FileUtils.mkdir_p(fake.join("files/tf-config/tenants/fleet"))
      fake.join("files/tf-config/tenants/fleet/backend.tf").write("# by hand\n")
      change = TenantRootRequest.new(tenant: tenant.reload).submit!(actor: operator)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
      expect(change.reload.failure).to eq("tf-config/tenants/fleet/ is already on main: remove it in a reviewed pull request first, then Write its root again")
    end
  end
end

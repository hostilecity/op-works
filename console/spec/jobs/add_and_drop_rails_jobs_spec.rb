require "rails_helper"

# A rail added to a tenant that was there, and dropped again (RAILS-ADD-DROP, ADR 0026 section 8), as the worker does both:
# nothing of the tenant's other rail is planned, written or named otherwise.
RSpec.describe "Adding and dropping a rail" do
  include_context "terraform stand-ins"

  let(:opnsense) { "https://opnsense.lan" }
  let(:merge_sha) { "c" * 40 }
  let(:access) { "tf-config/projects/network/access_tenant_payments.tf" }
  # One from before tenants could have several: its key is its name.
  let!(:payments) { new_tenant!("payments", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", interface_identifier: "opt8", root_written: true) }
  let!(:web) { on_rail!(payments, "web-1", nil, ipv4: "10.27.192.2") }

  def resource(address, *actions, type: address[/([a-z_]+)\.[a-z_]+(?:\[|\z)/, 1], after: {}, before: nil) = { "address" => address, "mode" => "managed", "type" => type, "change" => { "actions" => actions, "before" => before, "after" => after } }

  def root_plan(*changes) = { "format_version" => "1.2", "resource_changes" => changes, "configuration" => { "root_module" => {} }, "prior_state" => { "values" => { "root_module" => { "child_modules" => [] } } } }

  def plans(**roots) = { payments: root_plan, host: root_plan, network: root_plan }.merge(roots).each { |root, plan| fake.join("plan_#{root}.json").write(plan.to_json) }

  def ok(path, answer = { result: "saved" }) = stub_request(:post, "#{opnsense}/api/#{path}").to_return(status: 200, body: answer.to_json)

  def rows(*rows) = { status: 200, body: { rows: }.to_json }

  def on_main(path) = fake.join("files", path)

  def write!(file)
    FileUtils.mkdir_p(on_main(File.dirname(file.path)))
    on_main(file.path).write(file.content)
  end

  before do
    state_bucket!
    Integration.transaction do
      Integration.for("opnsense").change!(settings: { url: opnsense }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator)
      Integration.for("vsphere_network").change!(settings: { server: "esxi.lan", user: "op-works-net" }, secret: "net-#{'n' * 20}", actor: operator)
    end
    %w[projects/network projects/host].each { FileUtils.mkdir_p(on_main("tf-config/#{_1}")) }
    write!(Generated::TenantsFile.new(entries: Tenant.file_entries.map(&:symbolize_keys)))
    Generated::TenantRoot.files(tenant: "payments", bucket: "tf-state-example").each { write!(_1) }
    ChangeRequest.create!(root: "network", title: "x", kind: "tenant", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago,
                          files: [ { "tenants" => { "tenant" => "payments", "step" => "assign", "entries" => Tenant.file_entries } } ], **ChangeRequest.requested_by(operator))
    fake.join("terraform").write(fake.join("terraform").read.sub(%{show) cat "#{fake}/plan.json" ;;}, %{show) cat "#{fake}/plan_$(basename "$PWD").json" ;;}))
    plans
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 201, body: { number: 42, html_url: "https://github.com/x/y/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:put, %r{/pulls/42/merge}).to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:patch, %r{/pulls/42}).to_return(status: 200, body: "{}", headers: { "Content-Type" => "application/json" })
    ok("kea/dhcpv4/set")
    %w[kea/service/reconfigure interfaces/assignment/reconfigure].each { ok(_1, status: "ok") }
    stub_request(:get, %r{/vlan_settings/search_item}).to_return(rows({ "if" => "igb2", "tag" => 2801, "vlanif" => "vlan01" }))
    stub_request(:get, "#{opnsense}/api/kea/dhcpv4/get").to_return(status: 200, body: { dhcpv4: { general: { interfaces: { opt31: { selected: "0" } } } } }.to_json)
    PortExposure.create!(instance: web, name: "https", ports: [ "443" ], protocol: "TCP")
  end

  def propose(change)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").where("parameters->>'change_request' = ?", change.id.to_s).order(:id).last.id)
    change.reload
  end

  def approve(change)
    stub_ci(ci_passed, branch: change.branch)
    answer("head", merge_sha)
    change.approve!(actor: operator, plan_hash: change.plan_hash) || raise(change.failure.to_s)
    change.reload
  end

  def apply(change)
    change.file_operations.each { |operation, file| operation == :delete ? FileUtils.rm_f(on_main(file)) : write!(file) }
    approve(change)
    Runs::ApplyJob.perform_now(change.apply_run_id)
    answer("head", main_sha)
    change.reload
  end

  def rail = payments.reload.rail_for("public")

  def add! = RailAddition.new(tenant: payments, posture: "public").submit!(actor: operator)

  def drop!(of = rail) = RailDrop.new(tenant: payments, rail: of).submit!(actor: operator)

  def laid = [ resource(%(module.tenant["payments/public"].opnsense_interfaces_vlan.this), "create"), resource(%(vsphere_host_port_group.tenant["payments/public"]), "create") ]

  def added!
    plans(network: root_plan(laid.first), host: root_plan(laid.last))
    apply(propose(add!))
    made = []
    stub_request(:get, %r{/assignment/search_item}).to_return { rows(*made) }
    stub_request(:post, "#{opnsense}/api/interfaces/assignment/add_item").to_return do
      made << { "identifier" => "opt31", "descr" => "t_payments_public", "if" => "vlan01", "ipaddr" => "10.28.192.1/28", "lock" => "1" }
      { status: 200, body: { result: "saved", uuid: "opt31" }.to_json }
    end
    run = Run.where(job_type: "tenant_assign").last
    Runs::TenantAssignJob.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
    plans
    apply(propose(rail.assign_change_request))
  end

  it "adds one in two changes, whose files leave the first rail as it is, and opens what is exposed at once" do
    before = on_main(Generated::TenantsFile::PATH).read[/"payments" = \{.*?\n  \}/m]
    change = add!
    expect(change).to have_attributes(title: "Add a public rail to payments", roots: %w[payments host network], tenant_rail: "payments/public")
    expect(payments.reload).to have_attributes(railed: true, posture: "protected", vlan_id: 2701, interface_identifier: "opt8", ready?: true)
    expect(rail).to have_attributes(state: "creating", vlan_id: 2801, change_request: change)
    expect(payments.rail_of(web)).to have_attributes(key: "payments", posture: "protected")
    expect(payments.waiting_rails).to be_empty # nothing to assign before its network is there
    expect(payments.start_assignment!(actor: operator)).to be_nil

    plans(network: root_plan(laid.first), host: root_plan(laid.last))
    expect(propose(change)).to have_attributes(state: "waiting_for_approval", failure: nil)
    files = change.file_operations.map(&:last)
    expect(files.map(&:path)).to eq([ Generated::TenantsFile::PATH, "tf-config/tenants/payments/providers.tf" ])
    expect(files.first.content).to include(before, '"payments/public" = {')
    expect(files.last.content).to include(%(tenant_port_group = try(var.tenants["payments"].interface, null)), %(rail_port_groups = {\n    public = try(var.tenants["payments/public"].interface, null)))
    apply(change)
    expect(lines(change.apply_run)).to include("Assigning t_payments_public's interface in OPNsense in a run of its own.")
  end

  it "is ready once its rules are applied, which list what it opens" do
    second = added!
    expect(second).to have_attributes(state: "applied", tenant_rail: "payments/public", root: "network")
    expect(second.tenant_access_for("payments")["openings"].sole).to include("from" => "payments/public", "vm" => "web-1", "port" => "https")
    expect(second.tenant_access_for("payments")["vms"]["web-1"]).not_to have_key("rail") # it is on the one with the tenant's name
    expect(ChangeTitle.of(second)).to eq("Finish setting up payments's public rail") if ChangeTitle.respond_to?(:of)
    expect(rail).to be_ready
    expect(ChangeRequest.where(kind: "tenant").order(:id).last.files.first.dig("tenants", "entries").map { [ _1["name"], _1["interface"] ] }).to eq([ [ "t_payments", "opt8" ], [ "t_payments_public", "opt31" ] ])
  end

  it "ends its change when a rail that didn't get made goes, so it can't be planned again" do
    change = add!
    change.update_columns(state: "failed", failure: "it stopped", pr_number: 42, replan_head_sha: "a" * 40)
    expect(change).to be_plan_again
    expect(drop!).to eq(:cleared)
    expect(change.reload).to have_attributes(state: "superseded", plan_again?: false, passed_on?: true)
  end

  it "waits for a change that may have been merged before it is dropped" do
    change = add!
    change.update_columns(state: "failed", pr_number: 42, approved_at: Time.current, approved_plan_hash: "x", approved_head_sha: "a" * 40)
    expect(RailDrop.new(tenant: payments, rail:).blocked).to have_attributes(what: "Change ##{change.id} comes first", change:)
  end

  it "refuses a first change that would do anything in the tenant's own root" do
    plans(network: root_plan(laid.first), host: root_plan(laid.last), payments: root_plan(resource("module.web-1.vsphere_virtual_machine.this", "update")))
    expect(propose(add!)).to have_attributes(state: "failed", failure: include("tenant payments's own root must plan no changes, but its plan would change module.web-1.vsphere_virtual_machine.this"))
    expect(payments.reload).to have_attributes(railed: false, all_rails: have_attributes(size: 1))
    expect(Tenant.next_free("public").first).to eq(2801)
  end

  describe "dropping one" do
    before { added! }

    # What OPNsense has of it, and its answers as it goes.
    def unassigned!
      held = [ { "identifier" => "opt31", "descr" => "t_payments_public", "if" => "vlan01", "ipaddr" => "10.28.192.1/28", "lock" => "1" } ]
      stub_request(:get, %r{/assignment/search_item}).to_return { rows(*held) }
      ok("interfaces/assignment/set_item/opt31")
      stub_request(:post, "#{opnsense}/api/interfaces/assignment/del_item/opt31").to_return { held.clear && { status: 200, body: { result: "deleted" }.to_json } }
      run = Run.where(job_type: "tenant_unassign").last
      Runs::TenantUnassignJob.perform_now(run.id)
      run.reload
    end

    def rules_gone(change) = [ resource(%(module.tenant["payments/public"].opnsense_firewall_filter.last[0]), "delete"), *change.rules_dropped.map { resource(_1, "delete") } ]

    it "takes its rules, its interface, then its network, and leaves the tenant's files as they were before it came" do
      providers = Generated::TenantRoot::File.new(tenant: "payments", file: "providers.tf", bucket: "tf-state-example").content
      first = drop!
      expect(first).to have_attributes(title: "Drop payments's public rail", roots: %w[network], tenant_step: "drop")
      expect(rail).to be_dropping
      expect(first.rules_dropped).to match_array([ %(module.access_tenant_payments.opnsense_firewall_filter.openings["#{first.rules_dropped.first[/o[0-9a-f]{6}/]}"]), 'module.access_tenant_payments.opnsense_firewall_alias.hosts["web-1"]',
                                                   'module.access_tenant_payments.opnsense_firewall_alias.ports["web-1/https"]' ])
      expect(first.files.last).to eq("delete" => access)
      plans(network: root_plan(*rules_gone(first)))
      expect(propose(first)).to have_attributes(state: "waiting_for_approval", failure: nil)
      apply(first)
      expect(ChangeRequest.tenant_access_state("payments")).to be_nil
      expect(ChangeRequest.tenant_access_states).to eq({})
      expect(lines(first.apply_run)).to include("Unassigning t_payments_public's interface in OPNsense in a run of its own.")

      last = nil
      expect(unassigned!).to have_attributes(state: "succeeded", summary: "t_payments_public is unassigned; change ##{(last = rail.drop_change_request).id} removes its VLAN device and port group.")
      expect(last).to have_attributes(title: "Finish dropping payments's public rail", roots: %w[payments network host])
      plans(network: root_plan(resource(laid.first["address"], "delete")), host: root_plan(resource(laid.last["address"], "delete")))
      # The tenant stays, and so does its deploy key's file, from before a key was one instance's.
      key = on_main(Generated::DeployKeyFile.path_for("payments")).tap { _1.dirname.mkpath }
      key.write(Generated::DeployKeyFile.new(tenant: "payments", public_key:).content)
      propose(last)
      expect(last).to have_attributes(failure: nil)
      expect(last.paths).not_to include(Generated::DeployKeyFile.path_for("payments"))
      expect(last.file_operations.last.last.content).to eq(providers)
      apply(last)
      expect(lines(last.apply_run).last).to eq("payments's public rail is dropped: VLAN 2801 and 10.28.192.0/28 are free again.")
      expect(payments.reload).to have_attributes(railed: false, state: "ready", posture: "protected", vlan_id: 2701, interface_identifier: "opt8")
      expect(TenantRail.pluck(:key)).to eq(%w[payments])
      expect(Tenant.next_free("public")).to eq([ 2801, IPAddr.new("10.28.192.0/28") ])
      expect(add!).to be_present # and made again
    end

    it "refuses a plan that deletes anything else" do
      first = drop!
      plans(network: root_plan(*rules_gone(first), resource(%(module.tenant["payments"].opnsense_firewall_filter.last[0]), "delete")))
      expect(propose(first)).to have_attributes(state: "failed", failure: include(%(module.tenant["payments"].opnsense_firewall_filter.last[0] (network, delete), which dropping a rail of payments never does)))
      expect(rail).to be_ready # and it stays
    end

    it "stays, with its rules, when the drop is rejected" do
      first = drop!
      plans(network: root_plan(*rules_gone(first)))
      propose(first)
      first.reject!(actor: operator)
      expect(rail).to have_attributes(state: "ready", drop_change_request_id: nil, interface_identifier: "opt31")
      expect(RailDrop.new(tenant: payments, rail:).blocked).to be_nil
    end

    it "is looked at again before the merge" do
      first = drop!
      plans(network: root_plan(*rules_gone(first)))
      approve(propose(first))
      on_rail!(payments, "edge-1", "public") # made by hand meanwhile
      Runs::ApplyJob.perform_now(first.apply_run_id)
      expect(first.reload).to have_attributes(state: "waiting_for_approval", merge_sha: nil, failure: "payments's public rail can't be dropped now. Move or retire edge-1 first. Nothing was merged")
    end

    it "looks in main's own files before each merge, and at the first plan" do
      file = on_main("tf-config/tenants/payments/instance_edge-1.tf")
      says = ->(network) { file.write(%(module "edge-1" {\n  source = "../../modules/vm"\n  network_id = #{network}\n}\n)) }
      says.("module.placement.rail_network_ids.public")
      first = drop!
      plans(network: root_plan(*rules_gone(first)))
      expect(propose(first)).to have_attributes(state: "failed", failure: "payments's public rail can't be dropped now. On main, instance_edge-1.tf has an instance on it: nothing was changed")
      says.("module.placement.tenant_network_id")
      first = drop!
      approve(propose(first))
      says.("var.somewhere")
      Runs::ApplyJob.perform_now(first.apply_run_id)
      expect(first.reload).to have_attributes(state: "waiting_for_approval", merge_sha: nil, failure: "payments's public rail can't be dropped now. On main, instance_edge-1.tf doesn't say which rail its instance is on. Nothing was merged")
      file.delete
      apply(first)
      unassigned!
      last = rail.drop_change_request
      plans(network: root_plan(resource(laid.first["address"], "delete")), host: root_plan(resource(laid.last["address"], "delete")))
      approve(propose(last))
      says.('module.placement.rail_network_ids["public"]')
      Runs::ApplyJob.perform_now(last.apply_run_id)
      expect(last.reload).to have_attributes(state: "waiting_for_approval", merge_sha: nil, failure: include("instance_edge-1.tf has an instance on it"))
    end

    # One whose plan was refused for something outside it, so that it can be planned again.
    def stopped!(change)
      change.update_columns(state: "failed", failure: "it stopped", pr_number: 42, replan_head_sha: "a" * 40)
      expect(change.reload).to be_plan_again
      change
    end

    it "ends a drop that stopped when it is dropped again, so the first can't go on once the second is rejected" do
      first = stopped!(drop!)
      second = drop!
      expect(first.reload).to have_attributes(state: "superseded", plan_again?: false)
      expect(Run.where(job_type: "pull_close").last.parameters["change_request"]).to eq(first.id)
      second.update_columns(state: "waiting_for_approval")
      second.reject!(actor: operator)
      expect(rail).to be_ready
      first.update_columns(state: "failed", replan_head_sha: "a" * 40)
      expect([ first.plan_again?, first.plan_again!(actor: operator) ]).to eq([ false, false ])
      first.update_columns(state: "proposing", replan_head_sha: "a" * 40)
      run = Runs.start!(job_type: "propose", parameters: { root: "network", change_request: first.id }, actor: operator)
      Runs::ProposeJob.perform_now(run.id)
      expect(first.reload).to have_attributes(state: "failed", plan_again?: false, failure: "the rail has moved on since this was asked for, so it can't go on. Nothing was changed")
      expect(rail).to be_ready
    end

    it "looks in main's own files when it is planned again too" do
      first = stopped!(drop!)
      on_main("tf-config/tenants/payments/instance_edge-1.tf").write(%(module "edge-1" {\n  source = "../../modules/vm"\n  network_id = module.placement.rail_network_ids.public\n}\n))
      allow_any_instance_of(Runs::ProposeJob).to receive(:refuse_gone_pull!) # rubocop:disable RSpec/AnyInstance
      expect(first.plan_again!(actor: operator)).to be(true)
      expect(propose(first)).to have_attributes(state: "failed", failure: include("instance_edge-1.tf has an instance on it: nothing was changed"))
    end

    it "isn't merged once its rail points to another change" do
      first = drop!
      plans(network: root_plan(*rules_gone(first)))
      approve(propose(first))
      payments.write_rail!(rail, drop_change_request_id: nil, state: "ready")
      Runs::ApplyJob.perform_now(first.apply_run_id)
      expect(first.reload).to have_attributes(state: "failed", merge_sha: nil, approved_at: nil, failure: include("the rail has moved on"))
      expect(rail).to be_ready
    end

    it "refuses an earlier request for the rail, planned again once it is being dropped" do
      drop!
      asked = ChangeRequest.create!(root: "payments", kind: "request", title: "x", state: "proposing", pr_number: 43, replan_head_sha: "a" * 40, **ChangeRequest.requested_by(operator),
                                    files: [ { "write" => { "name" => "edge-1", "network" => "tenant", "rail" => "public", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian12_64Guest", "dns_zone" => "example.net", "image_ovf" => "/rails/storage/images/debian12.ova", "disk_label" => "disk0" } } ])
      Runs::ProposeJob.perform_now(Runs.start!(job_type: "propose", parameters: { root: "payments", change_request: asked.id }, actor: operator).id)
      expect(asked.reload).to have_attributes(state: "failed", failure: "the rail it goes on is being dropped: nothing was changed")
      payments.write_rail!(rail, state: "ready", held_until: Time.utc(2030, 1, 1, 12, 5))
      asked.update_columns(state: "proposing", replan_head_sha: "a" * 40)
      travel_to(Time.utc(2030, 1, 1, 12, 0)) { Runs::ProposeJob.perform_now(Runs.start!(job_type: "propose", parameters: { root: "payments", change_request: asked.id }, actor: operator).id) }
      expect(asked.reload).to have_attributes(state: "failed", failure: "an instance just left the rail it goes on, which is free again at 12:05 UTC: nothing was changed")
    end

    it "waits for the owner when OPNsense won't unassign it, and goes on once he has" do
      first = drop!
      plans(network: root_plan(*rules_gone(first)))
      apply(propose(first))
      stub_request(:get, %r{/assignment/search_item}).to_return(rows({ "identifier" => "opt31", "descr" => "t_payments_public", "if" => "vlan01", "ipaddr" => "10.28.192.1/28", "lock" => "1" }))
      stub_request(:post, %r{/assignment/set_item/opt31}).to_return(status: 403, body: "")
      Runs::TenantUnassignJob.perform_now(Run.where(job_type: "tenant_unassign").last.id)
      expect(payments.reload).to have_attributes(state: "ready", note: nil)
      expect(RailDrop.new(tenant: payments, rail:)).to have_attributes(by_hand?: true, stopped?: true, next_step: :unassign)

      # Another tenant's change meanwhile neither undoes the drop nor goes ahead of it.
      expect(Tenant.file_entries.map { [ _1["name"], _1["interface"] ] }).to eq([ [ "t_payments", "opt8" ], [ "t_payments_public", nil ] ])

      stub_request(:get, %r{/assignment/search_item}).to_return(rows)
      run = Runs.start!(job_type: "tenant_unassign", parameters: { tenant: "payments", step: "verify", rail: "public" }, actor: operator)
      Runs::TenantUnassignJob.perform_now(run.id)
      expect(run.reload.state).to eq("succeeded")
      expect(rail.drop_change_request.tenant_step).to eq("remove")
      rail.drop_change_request.update_columns(state: "waiting_for_approval")
      rail.drop_change_request.reject!(actor: operator)
      expect(RailDrop.new(tenant: payments, rail:)).to have_attributes(stopped?: true, next_step: :remove)
      expect(drop!.tenant_step).to eq("remove")
    end

    it "drops the one with the tenant's name too, once nothing is on it" do
      web.update!(removed_at: Time.current)
      FileUtils.rm_f(on_main(access))
      first = drop!(payments.reload.bare_rail)
      expect(first.files.first.dig("tenants", "entries").find { _1["name"] == "t_payments" }["interface"]).to be_nil
      plans(network: root_plan)
      apply(propose(first))
      stub_request(:get, %r{/assignment/search_item}).to_return(rows)
      stub_request(:get, "#{opnsense}/api/kea/dhcpv4/get").to_return(status: 200, body: { dhcpv4: { general: { interfaces: {} } } }.to_json)
      Runs::TenantUnassignJob.perform_now(Run.where(job_type: "tenant_unassign").last.id)
      last = payments.reload.bare_rail.drop_change_request
      expect(last.file_operations.last.last.content).to include("rail_port_groups").and(satisfy { !_1.include?("tenant_port_group") })
      apply(propose(last))
      expect(payments.reload).to have_attributes(railed: true, posture: "public", vlan_id: 2801, interface_identifier: "opt31", all_rails: have_attributes(size: 1))
      expect(Tenant.next_free("protected").first).to eq(2701)
      expect(TenantRail.by_key("payments")).to be_nil
    end
  end
end

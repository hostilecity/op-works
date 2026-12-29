require "rails_helper"

# A tenant with several rails (RAILS-CREATE, ADR 0026): made in two changes whatever their number, one stuck beside others
# that work, deleted in one go, and its ports exposed and closed by changes whose plans do nothing else.
RSpec.describe "Rails' jobs" do
  include_context "terraform stand-ins"

  let(:opnsense) { "https://opnsense.lan" }
  let(:merge_sha) { "c" * 40 }
  let(:shop) { Tenant.find_by!(key: "shop") }

  def resource(address, *actions, type: address[/([a-z_]+)\.[a-z_]+(?:\[|\z)/, 1], after: {}, before: nil) = { "address" => address, "mode" => "managed", "type" => type, "change" => { "actions" => actions, "before" => before, "after" => after } }

  def root_plan(*changes, **rest) = { "format_version" => "1.2", "resource_changes" => changes, "configuration" => { "root_module" => {} }, "prior_state" => { "values" => { "root_module" => { "child_modules" => [] } } }, **rest.stringify_keys }

  def plans(**roots) = roots.each { |root, plan| fake.join("plan_#{root}.json").write(plan.to_json) }

  def rows(*rows) = { status: 200, body: { rows: }.to_json }

  def ok(path, answer = { result: "saved" }) = stub_request(:post, "#{opnsense}/api/#{path}").to_return(status: 200, body: answer.to_json)

  before do
    state_bucket!
    Integration.transaction do
      Integration.for("opnsense").change!(settings: { url: opnsense }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator)
      Integration.for("vsphere_network").change!(settings: { server: "esxi.lan", user: "op-works-net" }, secret: "net-#{'n' * 20}", actor: operator)
    end
    %w[projects/network projects/host generated].each { FileUtils.mkdir_p(fake.join("files/tf-config", _1)) }
    fake.join("files/tf-config/generated/tenants.tfvars").write(Generated::TenantsFile.of([]).content)
    FileUtils.mkdir_p(fake.join("files/tf-config/modules/tenant"))
    fake.join("files/tf-config/modules/tenant/main.tf").write(%(resource "opnsense_firewall_filter" "wall" {\n}\n))
    fake.join("terraform").write(fake.join("terraform").read.sub(%{show) cat "#{fake}/plan.json" ;;}, %{show) cat "#{fake}/plan_$(basename "$PWD").json" ;;}))
    plans(shop: root_plan, host: root_plan, network: root_plan)
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 201, body: { number: 42, html_url: "https://github.com/x/y/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:put, %r{/pulls/42/merge}).to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:post, "#{opnsense}/api/diagnostics/firewall/query_states").to_return(status: 403, body: "")
  end

  def propose(change = ChangeRequest.order(:id).last)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").where("parameters->>'change_request' = ?", change.id.to_s).order(:id).last.id)
    change.reload
  end

  def apply(change)
    change.file_operations.each do |operation, file|
      next FileUtils.rm_f(fake.join("files", file)) if operation == :delete

      FileUtils.mkdir_p(fake.join("files", File.dirname(file.path)))
      fake.join("files", file.path).write(file.content)
    end
    stub_ci(ci_passed, branch: change.branch)
    answer("head", merge_sha)
    change.approve!(actor: operator, plan_hash: change.plan_hash) || raise(change.failure.to_s)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    answer("head", main_sha)
    change.reload
  end

  describe "making one" do
    def requested(*postures) = TenantRequest.new(name: "shop", postures:).submit!(actor: operator)

    it "refuses public and private together until the wall between them is on main" do
      fake.join("files/tf-config/modules/tenant/main.tf").write("")
      expect(propose(requested("public", "private"))).to have_attributes(state: "failed", failure: "public networks can still reach private ones, so a tenant can't have both yet. Nothing was changed")
      expect(Tenant.exists?(key: "shop")).to be(false)
      expect(propose(requested("public", "protected")).state).to eq("waiting_for_approval")
    end

    it "takes two approvals, and goes on when OPNsense refuses one of three" do
      groups = %w[public protected private].map { resource(%(vsphere_host_port_group.tenant["shop/#{_1}"]), "create") }
      plans(host: root_plan(*groups), network: root_plan(*%w[public protected private].map { resource(%(module.tenant["shop/#{_1}"].opnsense_interfaces_vlan.this), "create") }))
      change = propose(requested("public", "protected", "private"))
      expect(change).to have_attributes(state: "waiting_for_approval", title: "Create tenant shop (public, protected and private)", roots: %w[shop host network])
      providers = change.file_operations.map(&:last).find { _1.path.end_with?("providers.tf") }.content
      expect(providers).to include("rail_port_groups = {", %(private   = try(var.tenants["shop/private"].interface, null) == null ? null : var.tenants["shop/private"].name))
      expect(Tenant.networked.sole.all_rails.map { [ _1.key, _1.vlan_id, _1.cidr ] }).to eq([ [ "shop/public", 2801, "10.28.192.0/28" ], [ "shop/protected", 2701, "10.27.192.0/28" ], [ "shop/private", 2901, "10.29.192.0/28" ] ])
      apply(change)
      expect(lines(change.apply_run)).to include("Assigning t_shop_public, t_shop_protected, and t_shop_private's interfaces in OPNsense in a run of its own.")

      stub_request(:get, %r{/vlan_settings/search_item}).to_return(rows(*[ %w[igb2 2801 vlan01], %w[igb1 2701 vlan02], %w[igb3 2901 vlan03] ].map { |on, tag, device| { "if" => on, "tag" => tag, "vlanif" => device } }))
      stub_request(:get, "#{opnsense}/api/kea/dhcpv4/get").to_return(status: 200, body: { dhcpv4: { general: { interfaces: { opt31: { selected: "0" }, opt32: { selected: "0" } } } } }.to_json)
      ok("kea/dhcpv4/set")
      ok("kea/service/reconfigure", status: "ok")
      ok("interfaces/assignment/reconfigure", status: "ok")
      made = []
      stub_request(:get, %r{/assignment/search_item}).to_return { rows(*made) }
      stub_request(:post, "#{opnsense}/api/interfaces/assignment/add_item").to_return do |request|
        asked = JSON.parse(request.body).values.first
        next { status: 403, body: "" } if asked["descr"] == "t_shop_protected"

        made << { "identifier" => "opt#{31 + made.size}", "descr" => asked["descr"], "if" => asked["if"], "ipaddr" => (asked["descr"] == "t_shop_public" ? "10.28.192.1/28" : "10.29.192.1/28"), "lock" => "1" }
        { status: 200, body: { result: "saved", uuid: made.last["identifier"] }.to_json }
      end
      run = Run.find_by!(job_type: "tenant_assign")
      Runs::TenantAssignJob.perform_now(run.id)
      second = shop.assign_change_request
      expect(run.reload).to have_attributes(state: "succeeded", summary: "Assigned t_shop_public as opt31 and t_shop_private as opt32; change ##{second.id} adds their DHCP, aliases and rules. t_shop_protected waits for you, on the tenant's page.")
      expect(second.title).to eq("Tenant shop: rules on opt31 and opt32")
      expect(shop.all_rails.map(&:state)).to eq(%w[creating awaiting_assignment creating])

      apply(propose(second))
      expect(lines(second.apply_run)).to include("Tenant shop is ready on Public and Private.")
      expect(shop.reload).to have_attributes(state: "ready", ready?: true)
      expect(shop.stuck_rails.map(&:posture)).to eq([ "protected" ])

      # The hand step for that one alone, and a change of its own.
      made << { "identifier" => "opt40", "descr" => "t_shop_protected", "if" => "vlan02", "ipaddr" => "10.27.192.1/28", "lock" => "1" }
      expect(shop.start_assignment!(actor: operator, step: "verify", interface: "opt40", rail: shop.all_rails.first)).to be_nil # that one is ready
      check = shop.start_assignment!(actor: operator, step: "verify", interface: "opt40", rail: shop.all_rails.second)
      expect(check.parameters).to eq("tenant" => "shop", "step" => "verify", "interface" => "opt40", "rail" => "protected")
      Runs::TenantAssignJob.perform_now(check.id)
      expect(check.reload.state).to eq("succeeded")
      third = shop.reload.assign_change_request
      expect(third.title).to eq("Tenant shop: rules on opt40")
      apply(propose(third))
      expect(shop.reload.all_rails.map(&:state).uniq).to eq([ "ready" ])
    end

    it "goes on without a rail whose VLAN device OPNsense doesn't list yet" do
      requested("public", "private").update_columns(state: "applied")
      stub_const("Runs::TenantAssignJob::DEVICE_WAITS", [])
      stub_request(:get, %r{/vlan_settings/search_item}).to_return(rows({ "if" => "igb2", "tag" => 2801, "vlanif" => "vlan01" }))
      stub_request(:get, "#{opnsense}/api/kea/dhcpv4/get").to_return(status: 200, body: { dhcpv4: { general: { interfaces: { opt31: { selected: "0" } } } } }.to_json)
      ok("kea/dhcpv4/set")
      %w[kea/service/reconfigure interfaces/assignment/reconfigure].each { ok(_1, status: "ok") }
      made = []
      stub_request(:get, %r{/assignment/search_item}).to_return { rows(*made) }
      stub_request(:post, "#{opnsense}/api/interfaces/assignment/add_item").to_return do
        made << { "identifier" => "opt31", "descr" => "t_shop_public", "if" => "vlan01", "ipaddr" => "10.28.192.1/28", "lock" => "1" }
        { status: 200, body: { result: "saved", uuid: "opt31" }.to_json }
      end
      run = shop.start_assignment!(actor: operator)
      Runs::TenantAssignJob.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "succeeded", summary: include("Assigned t_shop_public as opt31", "t_shop_private waits for you"))
      expect(shop.reload.assign_change_request.title).to eq("Tenant shop: rules on opt31")
      expect(shop.waiting_rails.map(&:posture)).to eq([ "private" ])
    end

    it "fails when none could be assigned, and tries them all again" do
      requested("public", "protected").update_columns(state: "applied")
      stub_request(:get, %r{/vlan_settings/search_item}).to_return(status: 403, body: "")
      run = shop.start_assignment!(actor: operator)
      Runs::TenantAssignJob.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused")
      expect(shop.reload).to have_attributes(state: "awaiting_assignment", waiting_rails: have_attributes(size: 2))
      expect(shop.start_assignment!(actor: operator)).to be_a(Run)
    end
  end

  it "opens the ports already exposed when a rail comes later, in a rules file of its own if there was none" do
    tenant = railed_tenant!("shop", "public", "protected", ready: %w[protected])
    web = on_rail!(tenant, "web-1", "protected", ipv4: "10.27.192.2")
    PortExposure.create!(instance: web, name: "https", ports: [ "443" ], protocol: "TCP")
    tenant.assigned!(device: "vlan01", identifier: "opt31", rail: tenant.all_rails.first)
    change = propose(tenant.propose_assigned!(actor: operator))
    expect(change).to have_attributes(state: "waiting_for_approval", failure: nil)
    expect(change.file_operations.map { _1.last.path }).to eq([ Generated::TenantsFile::PATH, "tf-config/projects/network/access_tenant_shop.tf" ])
    expect(change.opens.size).to eq(1)
  end

  it "deletes one with all its rails: their rules, their interfaces one after another, then their networks" do
    tenant = railed_tenant!("shop", "public", "protected", interfaces: { "public" => "opt31", "protected" => "opt32" })
    ChangeRequest.create!(root: "network", title: "x", kind: "tenant", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago,
                          files: [ { "tenants" => { "tenant" => "shop", "step" => "assign", "entries" => Tenant.file_entries } } ], **ChangeRequest.requested_by(operator))
    # Main has its root, with nothing in its state.
    Generated::TenantRoot.entries(tenant: "shop", bucket: "tf-state-example", rails: tenant.postures).each do |entry|
      file = Generated::TenantRoot::File.new(**entry["tenant_root"].symbolize_keys)
      FileUtils.mkdir_p(fake.join("files", File.dirname(file.path)))
      fake.join("files", file.path).write(file.content)
    end
    plans(network: root_plan(*%w[public protected].map { resource(%(module.tenant["shop/#{_1}"].opnsense_firewall_filter.last[0]), "delete") }))
    drop = propose(TenantDeletion.new(tenant:).submit!(actor: operator))
    expect(drop).to have_attributes(state: "waiting_for_approval", title: "Tenant shop: remove its rules from opt31 and opt32")
    expect(drop.files.first.dig("tenants", "entries").map { _1["interface"] }).to eq([ nil, nil ])
    apply(drop)
    expect(shop.all_rails.map(&:state)).to eq(%w[deleting deleting])

    held = [ [ "opt31", "t_shop_public", "vlan01", "10.28.192.1/28" ], [ "opt32", "t_shop_protected", "vlan02", "10.27.192.1/28" ] ].map { |id, name, on, cidr| { "identifier" => id, "descr" => name, "if" => on, "ipaddr" => cidr, "lock" => "1" } }
    stub_request(:get, %r{/assignment/search_item}).to_return { rows(*held) }
    stub_request(:get, "#{opnsense}/api/kea/dhcpv4/get").to_return(status: 200, body: { dhcpv4: { general: { interfaces: { opt31: { selected: "1" }, opt32: { selected: "1" } } } } }.to_json)
    %w[kea/dhcpv4/set interfaces/assignment/set_item/opt31 interfaces/assignment/set_item/opt32].each { ok(_1) }
    %w[kea/service/reconfigure interfaces/assignment/reconfigure].each { ok(_1, status: "ok") }
    %w[opt31 opt32].each { |id| stub_request(:post, "#{opnsense}/api/interfaces/assignment/del_item/#{id}").to_return { held.reject! { _1["identifier"] == id } && { status: 200, body: { result: "deleted" }.to_json } } }
    run = Run.find_by!(job_type: "tenant_unassign")
    Runs::TenantUnassignJob.perform_now(run.id)
    remove = shop.reload.delete_change_request
    expect(run.reload).to have_attributes(state: "succeeded", summary: "t_shop_public and t_shop_protected are unassigned; change ##{remove.id} removes their VLAN devices and port groups.")
    expect(remove.title).to eq("Delete tenant shop: its VLAN devices and port groups and its root")
    plans(network: root_plan(*%w[public protected].map { resource(%(module.tenant["shop/#{_1}"].opnsense_interfaces_vlan.this), "delete") }), host: root_plan(*%w[public protected].map { resource(%(vsphere_host_port_group.tenant["shop/#{_1}"]), "delete") }))
    answer("parent", merge_sha)
    apply(propose(remove))
    expect(lines(remove.apply_run).last).to eq("Tenant shop is deleted: VLAN 2801 and 10.28.192.0/28 and VLAN 2701 and 10.27.192.0/28 are free again.")
    expect([ Tenant.exists?(key: "shop"), TenantRail.count ]).to eq([ false, 0 ])
    expect(Tenant.next_free("public").first).to eq(2801)
  end

  describe "exposing a port" do
    let!(:tenant) { railed_tenant!("shop", "public", "protected", interfaces: { "public" => "opt31", "protected" => "opt32" }) }
    let!(:web) { on_rail!(tenant, "web-1", "protected", ipv4: "10.27.192.2") }
    let(:own) { "module.access_tenant_shop" }

    def exposed(operation = "expose") = ExposeRequest.new(instance: web, operation:, params: { "name" => "https", "ports" => "443", "protocol" => "TCP" }).submit!(actor: operator)

    def id_of(change) = change.exposure["opens"].sole["id"]

    # What the module makes of it.
    def opening(change, *actions, **over)
      filter = { "action" => "pass", "direction" => "in", "protocol" => "TCP", "source" => { "net" => tenant.all_rails.first.alias_name }, "destination" => { "net" => Generated::TenantAccessFile.host_alias("web-1"), "port" => Generated::TenantAccessFile.port_alias("web-1", "https") } }
      values = { "interface" => { "interface" => [ "opt31" ] }, "filter" => filter }.deep_merge(over.deep_stringify_keys)
      made = actions == [ "create" ]
      sides = ->(value) { { (made ? :after : :before) => value, (made ? :before : :after) => nil } }
      [ resource(%(#{own}.opnsense_firewall_filter.openings["#{id_of(change)}"]), *actions, **sides.(values)),
        resource(%(#{own}.opnsense_firewall_alias.hosts["web-1"]), *actions, **sides.({ "type" => "host", "name" => Generated::TenantAccessFile.host_alias("web-1"), "content" => [ "web-1.example.net" ] })),
        resource(%(#{own}.opnsense_firewall_alias.ports["web-1/https"]), *actions, **sides.({ "type" => "port", "name" => Generated::TenantAccessFile.port_alias("web-1", "https"), "content" => [ "443" ] })) ]
    end

    def ready
      change = exposed
      plans(network: root_plan(*opening(change, "create")))
      propose(change)
    end

    it "opens that port and nothing else, and has it exposed once it is applied" do
      change = ready
      expect(change).to have_attributes(state: "waiting_for_approval", closing: nil)
      expect(web.port_exposures.count).to eq(0)
      expect(apply(change).state).to eq("applied")
      expect(web.port_exposures.sole.name).to eq("https")
      expect(RailOpenings.of("shop", "web-1").sole["id"]).to eq(id_of(change))
    end

    it "refuses a plan that does anything the approval doesn't list, or opens it to someone else" do
      other = resource(%(#{own}.opnsense_firewall_filter.openings["o999999"]), "create")
      made = ->(change, **over) { opening(change, "create", **over) }
      { "the plan would open #{own}.opnsense_firewall_filter.openings[\"o999999\"], which this change doesn't list" => ->(change) { [ *made.(change), other ] },
        "the plan would also delete #{own}.opnsense_firewall_filter.targets[\"t1\"]" => ->(change) { [ *made.(change), resource(%(#{own}.opnsense_firewall_filter.targets["t1"]), "delete") ] },
        "the plan would also create #{own}.opnsense_firewall_filter.openings[" => ->(change) { made.(change, interface: { interface: [ "opt32" ] }) },
        "the plan would also create" => ->(change) { made.(change, filter: { source: { net: "any" } }) }, "the plan doesn't open the port" => ->(_) { [] } }.each do |why, plan|
        change = exposed
        plans(network: root_plan(*plan.(change)))
        expect(propose(change)).to have_attributes(state: "failed", failure: start_with(why)), why
      end
      change = exposed
      plans(network: root_plan(*made.(change), complete: false))
      expect(propose(change).failure).to start_with("Terraform left some of it for a later plan")
    end

    describe "and closing it" do
      let(:change) do
        apply(ready)
        exposed("remove").tap { |closing| plans(network: root_plan(*opening(closing, "delete"))) }
      end

      it "says before the approval that open connections last, when the key can't end them" do
        expect(propose(change).closing).to eq("pairs" => [ { "from" => "10.28.192.0/28", "vm" => "web-1", "address" => "10.27.192.2", "ports" => [ "443" ], "protocol" => "TCP" } ], "lasts" => false, "clears" => false)
        expect(RailClosing.new(change).words).to eq("Connections that are open stay open until they end.")
        expect(web.port_exposures.count).to eq(1)
        expect(apply(change).state).to eq("applied")
        expect(web.port_exposures.count).to eq(0)
        expect(RailClosing.new(change).words).to be_nil
      end

      it "ends them when it can, and says so when that didn't work" do
        list = stub_request(:post, "#{opnsense}/api/diagnostics/firewall/query_states").to_return(rows({ "id" => "a1/b1", "src_addr" => "10.28.192.3", "dst_addr" => "10.27.192.2", "dst_port" => "443", "proto" => "tcp" }))
        ended = stub_request(:post, "#{opnsense}/api/diagnostics/firewall/del_state/a1/b1").to_return({ status: 200, body: "{}" }, { status: 500, body: "" })
        propose(change)
        expect(RailClosing.new(change).words).to eq("Connections that are open are ended too.")
        expect(ended).not_to have_been_requested
        apply(change)
        expect(ended).to have_been_requested.once
        expect(list).to have_been_requested.twice
        expect(change.closing["done"]).to be(true)
        expect(lines(change.apply_run)).to include("Ended 1 open connection through what was closed.")

        Runs::ApplyJob.new.tap { |job| job.instance_variable_set(:@integrations, { "opnsense" => Integration.for("opnsense") }); job.instance_variable_set(:@credentials, { "opnsense" => "k:s" }); job.instance_variable_set(:@run, change.apply_run) }
                      .send(:end_connections, change, RunLog.new(change.apply_run))
        expect(RailClosing.new(change.reload).words).to eq("Connections that were open may still be open. OPNsense didn't end them.")
        expect(change.state).to eq("applied")
      end

      it "refuses a plan that takes away more" do
        change
        plans(network: root_plan(*opening(change, "delete"), resource('module.access_tenant_ci.opnsense_firewall_filter.egress["e1"]', "delete")))
        expect(propose(change).failure).to start_with(%(the plan would also delete module.access_tenant_ci.opnsense_firewall_filter.egress["e1"]))
      end
    end
  end
end

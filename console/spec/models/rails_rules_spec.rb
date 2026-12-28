require "rails_helper"

# A tenant with several rails beside others (RAILS-CREATE, ADR 0026 section 6): one of its rails is a rule's source, and what
# may reach it, what it reaches and where an instance moves to go by the rail.
RSpec.describe "Rules by rail" do
  let(:operator) { create(:operator) }
  let(:shop) { railed_tenant!("shop", "public", "protected", "private") }
  let(:web) { on_rail!(shop, "web-1", "protected") }
  let(:db) { on_rail!(shop, "db-1", "private") }
  let(:edge) { on_rail!(shop, "edge-1", "public") }

  def port(instance, name = "https", ports = "443") = PortExposure.create!(instance:, name:, ports: [ ports ], protocol: "TCP")

  def request(tenant, operation, **params) = TenantAccessRequest.new(tenant:, operation:, params:)

  def problem(form) = form.valid? ? nil : form.errors.full_messages.to_sentence

  describe TenantAccessRequest do
    let!(:ci) { railed_tenant!("ci", "public", "protected") }

    before { [ web, edge ].each { port(_1) } && port(db, "pg", "5432") }

    it "takes one rail of another tenant for a source, and each target by its own rail" do
      form = request(shop, "add_rule", source: "tenant:ci/protected", targets: %w[db-1/pg web-1/https])
      expect(problem(form)).to be_nil
      expect(form.file.state["rules"].sole).to include("source" => "ci/protected")
      expect(form.file.state["vms"].transform_values { _1["rail"] }).to eq("db-1" => "shop/private", "web-1" => "shop/protected")
      expect(form.submit!(actor: operator).title).to eq("Allow tenant ci, protected into shop")
      expect(problem(request(shop, "add_rule", source: "tenant:ci/public", targets: %w[web-1/https db-1/pg]))).to eq("Instance db-1 is on the private rail. Public: private never takes traffic from public tenants")
      expect(problem(request(shop, "add_rule", source: "tenant:ci", targets: %w[web-1/https]))).to eq("Ci isn't a ready tenant") # which of its rails
      expect(problem(request(shop, "add_rule", source: "tenant:shop/public", targets: %w[web-1/https]))).to eq("Same tenant: expose the port instead")
    end

    it "opens the internet to its public rail alone" do
      expect(problem(request(shop, "add_rule", source: "internet:", targets: %w[edge-1/https], wan_ports: { "edge-1/https" => "8443" }))).to be_nil
      expect(problem(request(shop, "add_rule", source: "internet:", targets: %w[web-1/https], wan_ports: { "web-1/https" => "8443" }))).to start_with("Instance web-1 is on the protected rail. Protected never takes internet traffic")
      inner = railed_tenant!("inner", "protected", "private")
      port(on_rail!(inner, "app-1", "protected"))
      expect(problem(request(inner, "add_rule", source: "internet:", targets: %w[app-1/https]))).to start_with("Protected never takes internet traffic")
    end

    it "asks which rail an outbound rule is from, and has each its own" do
      OpnsenseAlias.record!([ { "name" => "Sentry", "type" => "host", "description" => "" } ])
      expect(problem(request(shop, "egress", aliases: %w[Sentry], ports: "443", protocol: "TCP"))).to eq("Choose which rail it is from")
      form = request(shop, "egress", aliases: %w[Sentry], ports: "443", protocol: "TCP", rail: "protected")
      expect(problem(form)).to be_nil
      expect(form.file.state["egress"].sole).to include("alias" => "Sentry", "rail" => "shop/protected")
      rules_on_main!(shop, egress: form.file.state["egress"])
      expect(problem(request(shop, "egress", aliases: %w[Sentry], ports: "443", protocol: "TCP", rail: "protected"))).to include("already reaches Sentry")
      expect(problem(request(shop, "egress", aliases: %w[Sentry], ports: "443", protocol: "TCP", rail: "private"))).to be_nil
      expect(TenantRules.new(tenant: shop).outbound.sole.detail).to eq("From protected")
    end

    it "keeps what its rails have open when a rule changes" do
      vms = { "web-1" => { "host" => "web-1.example.net", "rail" => "shop/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } }
      rules_on_main!(shop, vms:, openings: [ { "id" => "o000001", "from" => "shop/public", "vm" => "web-1", "port" => "https" } ])
      form = request(shop, "add_rule", source: "tenant:ci/protected", targets: %w[db-1/pg])
      expect(problem(form)).to be_nil
      expect(form.file.state["openings"].sole["id"]).to eq("o000001")
      expect(form.file.state["vms"].keys).to eq(%w[db-1 web-1])
    end

    it "shows the rules from it in the other tenant, by its rail" do
      rules_on_main!(ci, vms: { "ci-1" => { "host" => "ci-1.example.net", "rail" => "ci/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
                         rules: [ { "id" => "r000001", "from" => "tenant", "source" => "shop/public", "targets" => [ { "id" => "t000001", "vm" => "ci-1", "port" => "https" } ] } ])
      expect(TenantRules.new(tenant: shop).outbound.sole).to have_attributes(label: "ci-1", detail: "instance in tenant ci, from public")
      expect(TenantRules.new(tenant: ci).inbound.sole).to have_attributes(label: "Tenant shop, public", detail: start_with("public · 10.28."))
      expect(NetworkMap.new(TenantsList.new(tenants: Tenant.networked.to_a, instance_rows: [], services: [])).reaches.map { [ _1.from, _1.to, _1.ports ] }).to eq([ [ "shop", "ci", [ "443" ] ] ])
      Instance.where(tenant: "shop").update_all(removed_at: Time.current)
      expect(TenantDeletion.new(tenant: shop).refusal).to include("tenant ci")
    end
  end

  describe ServiceReach do
    def reach(rail, to: nil)
      Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://#{to}", dashboard_url: "https://fleet.example.com" }, secret: "x" * 40, actor: operator) } if to
      described_class.new(tenant: shop, rail: shop.rail_for(rail), catalog: ServiceCatalog.new(Rails.root.join("..")), family: "debian13", services: { "docker" => {}, "fleet_agent" => {} })
    end

    it "goes by the rail: the web is open from public, and a rule is one rail's" do
      OpnsenseAlias.record!([ { "name" => "Docker_apt", "type" => "host", "description" => "" } ])
      apt = ->(rail) { reach(rail).rows.find { _1.aliases.include?("Docker_apt") } }
      expect(apt.("public").state).to eq(:in_place)
      expect(apt.("protected").state).to eq(:missing)
      row = apt.("protected")
      rules_on_main!(shop, egress: [ { "id" => "e000001", "alias" => "Docker_apt", "ports" => row.port, "protocol" => row.protocol, "rail" => "shop/protected" } ])
      expect([ apt.("protected").state, apt.("private").state ]).to eq(%i[in_place missing])
    end

    it "reaches another service of its own tenant on its rail, or behind it once the port is open" do
      state = ->(rail, instance) { reach(rail, to: instance.dns_name).send(:another_service, ServiceDestination.allocate.tap { |found| allow(found).to receive(:instance).and_return("fleet_cmdb") }) }
      expect(state.("protected", web)).to eq(state: :in_place, alias_name: "web-1")
      expect(state.("public", web)).to eq(state: :by_hand, note: "web-1 doesn't expose port 443. Expose it first.")
      expect(state.("private", web)[:note]).to eq("web-1 is on the protected rail, which private never reaches.")
      expect(state.("public", db)[:note]).to eq("db-1 is on the private rail, which public never reaches.")
      rules_on_main!(shop, vms: { "web-1" => { "host" => "web-1.example.net", "rail" => "shop/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
                           openings: [ { "id" => "o000001", "from" => "shop/public", "vm" => "web-1", "port" => "https" } ])
      expect(state.("public", web)).to eq(state: :in_place, alias_name: "web-1")
    end
  end

  describe MoveRequest do
    let(:app) do
      Instance.create!(tenant: "home", name: "app-1", address: "module.app-1", in_git: true, in_state: true, network: "tenant", dns_name: "app-1.example.net", ipv4: "10.27.193.2", power_state: "on", observed_at: Time.current,
                       file_values: { "name" => "app-1", "network" => "tenant", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian12_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0" })
    end

    before { new_tenant!("home", vlan_id: 2790, subnet: "10.27.200.0/28", root_written: true, interface_identifier: "opt90") && shop }

    it "goes onto one of a tenant's rails" do
      expect(described_class.new(instance: app).targets.map { [ _1.key, _1.words ] }).to eq([ [ "shop/public", "shop · public · 13 addresses left" ], [ "shop/protected", "shop · protected · 13 addresses left" ], [ "shop/private", "shop · private · 13 addresses left" ] ])
      expect(described_class.new(instance: app, target: "shop").target_refusal).to eq("Choose which of shop's rails app-1 goes onto.")
      move = described_class.new(instance: app, target: "shop/private")
      expect([ move.target_refusal, move.target_choice, move.target_values["rail"] ]).to eq([ nil, "shop/private", "private" ])
      change = move.submit!(actor: operator)
      expect(change).to have_attributes(root: "shop", target_rail: have_attributes(key: "shop/private"), move_choice: "shop/private")
      expect(change.file_operations.first.last.content).to include("network_id = module.placement.rail_network_ids.private")
    end

    it "is refused onto a rail that isn't ready, is full, or would open what it exposes" do
      half = railed_tenant!("half", "public", "protected", ready: %w[protected])
      expect(described_class.new(instance: app, target: "half/public").target_refusal).to eq("app-1 can't move onto half's public rail: it isn't ready.")
      13.times { |i| on_rail!(half, "full-#{i}", "protected") }
      expect(described_class.new(instance: app, target: "half/protected").target_refusal).to include("is full")
      expect([ half.reload.full?, half.full?(half.all_rails.first) ]).to eq([ true, false ])
      port(app)
      expect(described_class.new(instance: app, target: "shop/protected").target_refusal).to eq("app-1 exposes https, which shop's public rail would reach: stop exposing it first, and expose it again once it has moved.")
      expect(described_class.new(instance: app, target: "shop/public").target_refusal).to be_nil
    end
  end

  it "takes an instance's openings away with it when it retires, and gives them its new name in a rename" do
    vms = { "web-1" => { "host" => "web-1.example.net", "rail" => "shop/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } }
    rules_on_main!(shop, vms:, openings: [ { "id" => "o000001", "from" => "shop/public", "vm" => "web-1", "port" => "https" } ])
    renamed = RenameRequest.new(instance: web, name: "app-1").renamed_rules(ChangeRequest.tenant_access_state("shop"))
    expect(renamed["openings"].sole["vm"]).to eq("app-1")
    retire = RetireRequest.new(instance: web)
    expect(retire.openings_losing.size).to eq(1)
    retire.send(:leave_rules, operator)
    change = ChangeRequest.order(:id).last
    expect(change).to have_attributes(kind: "access", target_path: "tf-config/projects/network/access_tenant_shop.tf", files: [ { "delete" => "tf-config/projects/network/access_tenant_shop.tf" } ])
    web.update_columns(ipv4: "10.27.192.2")
    expect(RailClosing.of(change)["pairs"].sole).to include("vm" => "web-1", "from" => shop.all_rails.first.cidr)
    Instance.where(name: "web-1").update_all(ipv4: nil)
    expect(RailClosing.of(change)).to eq("pairs" => [], "lasts" => true, "some" => true) # an address that isn't known: never said to be ended
  end

  it "knows both ends of what a change closes, whoever the rule let in, and says so when it doesn't" do
    Instance.create!(tenant: "legacy/fleet", name: "old-1", address: "module.old-1", in_git: true, in_state: true, ipv4: "192.0.2.21", observed_at: Time.current)
    ci = railed_tenant!("ci", "public")
    web.update_columns(ipv4: "10.27.192.2")
    froms = [ [ "tenant", "ci/public" ], [ "network", "public" ], [ "instance", "old-1" ], [ "instance", "gone-1" ] ]
    pairs = froms.map do |from, source|
      state = { "tenant" => "shop", "vms" => { "web-1" => { "host" => "web-1.example.net", "rail" => "shop/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
                "rules" => [ { "id" => "r000001", "from" => from, "source" => source, "targets" => [ { "id" => "t000001", "vm" => "web-1", "port" => "https" } ] } ] }
      allow(ChangeRequest).to receive(:tenant_access_state).with("shop").and_return(state)
      change = ChangeRequest.new(kind: "access", target_path: Generated::TenantAccessFile.path_for("shop"), files: [ { "delete" => Generated::TenantAccessFile.path_for("shop") } ])
      RailClosing.of(change).then { |found| found["lasts"] ? :lasts : found["pairs"].sole["from"] }
    end
    expect(pairs).to eq([ ci.rail.cidr, "10.28.0.0/24", "192.0.2.21", :lasts ])
  end

  it "ends nothing that another rule still lets in when one is closed" do
    ci = railed_tenant!("ci", "public")
    edge.update_columns(ipv4: "10.28.192.9")
    vms = { "edge-1" => { "host" => "edge-1.example.net", "rail" => "shop/public", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" }, "ssh" => { "ports" => [ "22" ], "protocol" => "TCP" },
                                                                                                                       "web" => { "ports" => [ "400:500" ], "protocol" => "TCP/UDP" }, "quic" => { "ports" => [ "443" ], "protocol" => "UDP" }, "all" => { "ports" => %w[22 443], "protocol" => "TCP" } } } }
    rule = ->(id, from, source, port) { { "id" => "r#{id}", "from" => from, "source" => source, "targets" => [ { "id" => "t#{id}", "vm" => "edge-1", "port" => port, **(from == "internet" ? { "wan_port" => 8443 + id.to_i } : {}) } ] }.compact }
    closing = lambda do |port, *kept|
      before = { "tenant" => "shop", "vms" => vms, "rules" => [ rule.("000001", "internet", nil, port), *kept ] }
      allow(ChangeRequest).to receive(:tenant_access_state).with("shop").and_return(before)
      RailClosing.of(ChangeRequest.new(kind: "access", files: [ { "tenant_access" => { "tenant" => "shop", "state" => before.merge("rules" => kept) } } ]))
    end
    expect(closing.("https", rule.("000002", "tenant", "ci/public", "https"), rule.("000003", "network", "private", "ssh"))["pairs"].sole).to include("from" => nil, "address" => "10.28.192.9", "except" => [ { "net" => ci.rail.cidr, "ports" => [ "443" ], "protocol" => "TCP" } ])
    # By the numbers, whatever the port is called.
    expect(closing.("https", rule.("000002", "tenant", "ci/public", "web"))["pairs"].sole["except"]).to eq([ { "net" => ci.rail.cidr, "ports" => [ "400:500" ], "protocol" => "TCP/UDP" } ])
    expect(closing.("https", rule.("000002", "tenant", "ci/public", "quic"))["pairs"].sole).not_to have_key("except")
    expect(closing.("https")["pairs"].sole).not_to have_key("except")
    expect(closing.("https", rule.("000002", "tenant", "gone/public", "https"))).to eq("pairs" => [], "lasts" => true, "some" => true) # whose network isn't known
    expect(closing.("ssh")).to eq("pairs" => [], "lasts" => true, "some" => true) # nor where SSH is always let in from
    NetworkSetting.create!(management: { "vpn" => { "interface" => "opt1", "net" => "10.27.0.0/24" } }, baseline: {}, read_at: Time.current)
    spared = [ { "net" => "10.27.0.0/24", "ports" => [ "22" ], "protocol" => "TCP" } ]
    expect([ closing.("ssh"), closing.("all") ].map { _1["pairs"].sole["except"] }).to eq([ spared, spared ])
    change = ChangeRequest.new(state: "waiting_for_approval", closing: { "pairs" => [ {} ], "lasts" => true, "clears" => true })
    expect(RailClosing.new(change).words).to eq("Connections to a closed port are ended too. Others stay open until they end.")
    change.closing["some"] = true
    expect(RailClosing.new(change).words).to eq("Some connections that are open stay open until they end.")
  end

  it "warns of the rail with the least room" do
    11.times { |i| on_rail!(shop, "db-#{i}", "private") }
    row = -> { TenantsList.new(tenants: [ shop.reload ], instance_rows: [], services: []).send(:rail_warned, shop, Instance.where(tenant: "shop").map { TenantsList::Place.new(name: _1.name, state: :on, rail: _1.rail) }) }
    expect(row.call).to have_attributes(label: "Nearly full", detail: "Private, 2 places left")
    2.times { |i| on_rail!(shop, "pg-#{i}", "private") }
    expect(row.call).to have_attributes(label: "Full", detail: "Private, no places left")
  end

  it "doesn't move an instance whose ports are open to another rail" do
    rules_on_main!(shop, vms: { "web-1" => { "host" => "web-1.example.net", "rail" => "shop/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
                         openings: [ { "id" => "o000001", "from" => "shop/public", "vm" => "web-1", "port" => "https" } ])
    blocked = MoveRequest.new(instance: web).send(:blocked_by_rules)
    expect(blocked.short).to eq("Stop exposing its [ports] first")
    expect(blocked.target).to eq(:network)
    expect(MoveRequest.new(instance: db).send(:blocked_by_rules)).to be_nil
  end

  it "says why a port couldn't be exposed when its file is refused" do
    allow(ChangeRequest).to receive(:propose!).and_raise(ArgumentError, "the file is no use")
    form = ExposeRequest.new(instance: web, operation: "expose", params: { "name" => "https", "ports" => "443", "protocol" => "TCP" })
    expect([ form.submit!(actor: operator), form.errors.full_messages ]).to eq([ nil, [ "The file is no use." ] ])
  end

  describe InstanceSettingsHelper, type: :helper do
    it "leads to the exposed ports" do
      expect(helper.send(:blocked_path, web, :network)).to eq("/instances/#{web.id}#network_heading")
    end
  end
end

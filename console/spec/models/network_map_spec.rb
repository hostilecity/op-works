require "rails_helper"

# Who reaches whom, from the rules on main, for a tenant's own page (NEW-LOOK).
RSpec.describe NetworkMap do
  let(:map) do
    instances = Instance.current.to_a
    described_class.new(TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: instances.map { row(_1) }, services: []))
  end

  def row(instance) = InstancesHelper::InstanceRow.new(instance:, state: [ :ok, "Running" ], chips: [], disk: nil)

  def reaches = map.reaches.map { [ _1.from, _1.to, _1.ports ] }

  it "has a card for each new tenant, one for the instances on a legacy network, and one line for each that reaches another" do
    sample_network!
    expect(map.cards.group_by(&:posture).transform_values { |cards| cards.map(&:name) }).to eq("public" => %w[analytics media shop], "protected" => %w[build payments Legacy], "private" => %w[identity])
    expect(map.cards.find(&:legacy?)).to have_attributes(key: "legacy:protected", names: %w[lb proxy-1])
    expect(reaches).to match_array([ [ "shop", "payments", %w[5432] ], [ "identity", "shop", %w[443] ], [ "payments", "identity", %w[443] ], [ "build", "analytics", %w[443] ], [ "legacy:protected", "build", %w[22] ] ]) # and none from the internet
  end

  it "has the Legacy card's instances by name, whatever order they are read in" do
    %w[proxy-1 lb web-9].each { |name| overview_vm!(name, "legacy/platform", network: "protected") }
    lists = [ Instance.current.order(:name), Instance.current.order(name: :desc) ].map do |instances|
      TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: instances.map { row(_1) }, services: [])
    end
    expect(lists.map { |list| described_class.new(list).cards.find(&:legacy?).names }).to eq([ %w[lb proxy-1 web-9] ] * 2)
  end

  it "has a tenant's ports open to the internet and its aliases, from instances' own files too" do
    overview_tenant!("shop")
    inbound!("shop", "web-1", "443", [ "internet", nil ])
    own = { "api" => { "network" => "tenant", "tenant" => "shop", "grants" => [ { "from" => "internet", "wan_port" => 9443 }, { "from" => "tenant", "source" => "payments" } ], "egress" => [ { "alias" => "Mail" } ] },
            "lb" => { "network" => "protected", "grants" => [ { "from" => "internet", "wan_port" => 1 } ], "egress" => [ { "alias" => "Other" } ] } }
    list = TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: [], services: [])
    found = described_class.new(list, instance_files: own)
    expect([ found.internet_ports("shop"), found.aliases("shop"), found.internet_ports("payments") ]).to eq([ %w[8443 9443], %w[Mail], [] ])
  end

  it "has a tenant's ports open to the VPN, which is no card" do
    overview_tenant!("shop")
    vms = { "web-1" => { "host" => "web-1.example.net", "ports" => { "https" => { "ports" => %w[443], "protocol" => "TCP" }, "dns" => { "ports" => [ "53" ], "protocol" => "UDP" } } } }
    tenant_file!("shop", { "vms" => vms, "rules" => [ { "id" => "r000001", "from" => "network", "source" => "vpn", "targets" => [ { "id" => "t000001", "vm" => "web-1", "port" => "https" }, { "id" => "t000002", "vm" => "web-1", "port" => "dns" } ] } ] })
    expect([ map.vpn_ports("shop"), map.vpn_ports("payments"), map.cards.map(&:key), map.reaches ]).to eq([ [ "53/udp", "443" ], [], %w[shop], [] ])
  end

  it "takes only what main has, joins every rule of two tenants, and names a legacy network when there are several" do
    overview_tenant!("shop")
    overview_tenant!("payments", posture: "protected")
    vms = { "ledger-1" => { "host" => "ledger-1.example.net", "ports" => { "https" => { "ports" => %w[443], "protocol" => "TCP" }, "dns" => { "ports" => [ "53", "8000:8010" ], "protocol" => "UDP" } } } }
    target = ->(id, port) { { "id" => id, "vm" => "ledger-1", "port" => port } }
    rules = [ { "id" => "r000001", "from" => "tenant", "source" => "shop", "targets" => [ target.("t000001", "https"), target.("t000002", "dns") ] },
              { "id" => "r000002", "from" => "network", "source" => "public", "targets" => [ target.("t000003", "https") ] },
              { "id" => "r000003", "from" => "tenant", "source" => "gone", "targets" => [ target.("t000004", "https") ] } ]
    tenant_file!("payments", { "vms" => vms, "rules" => rules })
    tenant_file!("shop", { "rules" => [] }).update_columns(state: "waiting_for_approval", merge_sha: nil, merged_at: nil)
    vm_file!("lb", { "network" => "protected", "host" => "lb.example.net", "exposures" => { "web" => { "ports" => [ "80" ], "protocol" => "TCP/UDP" } }, "egress" => [],
                     "grants" => [ { "id" => "g000001", "exposure" => "web", "from" => "network", "source" => "public" }, { "id" => "g000002", "exposure" => "web", "from" => "internet", "wan_port" => 8443 } ] })
    overview_vm!("lb", "legacy/platform", network: "protected")
    expect(reaches).to eq([ [ "legacy:public", "legacy:protected", [ "80/tcp/udp" ] ], [ "legacy:public", "payments", [ "443" ] ], [ "shop", "payments", [ "53/udp", "443", "8000-8010/udp" ] ] ])
    expect(map.cards.find { _1.key == "legacy:public" }.places).to eq([]) # a rule lets it in, so it has a card, with none left on it
  end

  it "leaves out a tenant's rule to itself, and shows an instance that has left the legacy network on its tenant alone" do
    overview_tenant!("shop")
    overview_vm!("web-1", "shop")
    inbound!("shop", "web-1", "443", [ "tenant", "shop" ])
    expect(map.reaches).to eq([])
    overview_tenant!("platform", posture: "protected")
    overview_vm!("moved", "legacy/platform", network: "tenant")
    list = TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: [], services: [])
    expect([ list.legacy_places, list.legacy_tenants ]).to eq([ {}, {} ])
    again = described_class.new(TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: Instance.current.map { row(_1) }, services: []))
    expect(again.cards.to_h { [ _1.name, _1.names ] }).to eq("shop" => %w[web-1], "platform" => %w[moved])
    overview_vm!("old", "legacy/platform", network: "protected")
    overview_vm!("older", "legacy/fleet", network: "protected")
    shared = TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: Instance.current.map { row(_1) }, services: [])
    expect([ shared.legacy_places.transform_values(&:size), shared.legacy_tenants ]).to eq([ { "protected" => 2 }, {} ]) # two legacy tenants' own: neither's page
  end

  it "counts an instance's own access file in a tenant as that tenant's" do
    overview_tenant!("shop")
    overview_tenant!("build", posture: "protected")
    overview_vm!("web-1", "shop")
    vm_file!("web-1", { "network" => "tenant", "tenant" => "shop", "host" => "web-1.example.net", "exposures" => { "web" => { "ports" => [ "443" ], "protocol" => "TCP" } }, "egress" => [],
                        "grants" => [ { "id" => "g000001", "exposure" => "web", "from" => "tenant", "source" => "build" } ] })
    expect(reaches).to eq([ [ "build", "shop", [ "443" ] ] ])
  end
end

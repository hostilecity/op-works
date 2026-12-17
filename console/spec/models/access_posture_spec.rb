require "rails_helper"

# What a VM's place on the network means for its access (ACCESS-V3): the posture rules (ADR 0024) and the built-in rows
# from the network project's settings.
RSpec.describe AccessPosture do
  let(:protected_tenant) { new_tenant!("shadetree", posture: "protected") }
  let(:other) { new_tenant!("fleet", posture: "protected") }

  def of(posture) = described_class.new(tenant: new_tenant!("t#{posture}", posture:))

  it "takes sources by posture (ADR 0024), and says why not in one line" do
    legacy = described_class.new(tenant: nil, network: "protected")
    expect(legacy).to have_attributes(legacy?: true, posture: nil, takes_legacy?: true, web_egress?: false, outbound_summary: nil)
    expect(%w[tenant network instance internet].map { legacy.accepts?(_1) }).to all(be(true))

    public = of("public")
    expect(%w[network instance internet].map { public.source_refusal(_1) }).to all(be_nil)
    expect(public.source_refusal("tenant", source_tenant: other)).to be_nil
    protected = described_class.new(tenant: protected_tenant)
    expect(protected.source_refusal("tenant", source_tenant: protected_tenant)).to eq("Same tenant: already allowed.")
    expect(protected.source_refusal("tenant", source_tenant: other)).to be_nil
    expect(protected.source_refusal("tenant", source_tenant: public.tenant)).to be_nil # public reaches protected by grant
    expect(%w[network instance].map { protected.source_refusal(_1) }).to all(be_nil)
    expect(protected.source_refusal("internet")).to eq("Protected never takes internet traffic. Use the Cloudflare tunnel on lb.")
    expect(protected.source_refusal("elsewhere")).to eq("Protected doesn't take this kind of source.")
    expect(protected).to have_attributes(takes_legacy?: true, web_egress?: false)
  end

  it "lets a private tenant take only protected tenants: no public or private one, no legacy /24 or VM on one, never the internet" do
    private = of("private")
    expect(private.source_refusal("tenant", source_tenant: other)).to be_nil
    expect(private.source_refusal("tenant", source_tenant: private.tenant)).to eq("Same tenant: already allowed.")
    expect(private.source_refusal("tenant", source_tenant: new_tenant!("lb", posture: "public"))).to eq("Public: private never takes traffic from public tenants.")
    expect(private.source_refusal("tenant", source_tenant: new_tenant!("homealert", posture: "private"))).to eq("Private: private never takes traffic from private tenants.")
    expect(private.source_refusal("network")).to eq("Private takes only protected tenants. Move the source into one first.")
    expect(private.source_refusal("instance")).to eq("Private takes only protected tenants. Move the source into one first.")
    expect(private.source_refusal("internet")).to eq("Private never takes internet traffic.")
    expect(private).to have_attributes(takes_legacy?: false, web_egress?: false)
  end

  it "says the same for an access file's grants, reading each source tenant's posture from its row" do
    other # protected
    lb = new_tenant!("lb", posture: "public")
    grants = [ { "id" => "g1", "from" => "tenant", "source" => "fleet" }, { "id" => "g2", "from" => "tenant", "source" => "lb" }, { "id" => "g3", "from" => "network", "source" => "protected" },
               { "id" => "g4", "from" => "instance", "source" => "ci" }, { "id" => "g5", "from" => "internet" }, { "id" => "g6", "from" => "tenant", "source" => "gone" } ]
    expect(described_class.refused("private", grants).map { _1["id"] }).to eq(%w[g2 g3 g4 g5 g6])
    expect(described_class.refused("protected", grants).map { _1["id"] }).to eq(%w[g5])
    expect(described_class.refused("public", grants)).to eq([])
    expect(described_class.refused("private", [ { "id" => "g5", "from" => "internet" } ]).size).to eq(1) # no tenant source: no lookup
    lb.destroy!
    expect(described_class.refused("protected", grants).map { _1["id"] }).to eq(%w[g5])
    expect(described_class.accepted_by(nil)).to eq([])
    expect(described_class.accepted_by("private")).to eq(%w[tenant])
    expect(%w[public protected private].map { described_class.limit(_1) }).to eq([ nil, "takes no grants from the internet", "takes grants only from protected tenants" ])
  end

  it "reads the built-in rows from the network project's settings, as its last plan recorded them" do
    posture = described_class.new(tenant: protected_tenant)
    expect(described_class.new(tenant: nil)).to have_attributes(inbound_builtins: [], outbound_builtins: [])
    expect(posture.inbound_builtins.map { [ _1.ports, _1.label, _1.detail ] }).to eq([ [ "Any", "shadetree", "same tenant" ], [ "22/tcp", "Management network", "not read yet" ] ])

    NetworkSetting.create!(management: { "legacy_protected" => { "interface" => "lan", "net" => "10.27.0.0/24" }, "ci_tenant" => { "interface" => "opt20", "net" => "10.27.193.0/28" } },
                           baseline: { "fleet_agent" => { "net" => "10.27.0.5", "port" => "443", "protocol" => "TCP" } }, read_at: Time.current)
    rows = described_class.new(tenant: protected_tenant).inbound_builtins(scope: "every instance")
    expect(rows.map { [ _1.ports, _1.service, _1.label, _1.detail ] }).to eq([ [ "Any", "all ports", "shadetree", "same tenant" ], [ "22/tcp", "ssh · every instance", "Management network", "10.27.193.0/28" ],
                                                                           [ "22/tcp", "ssh · every instance", "Management network", "10.27.0.0/24" ] ])
    expect(described_class.new(tenant: protected_tenant).outbound_builtins.map { [ _1.ports, _1.label, _1.note ] })
      .to eq([ [ "53, 123, 4460", "OPNsense", "DNS to the tenant's gateway, and time to anywhere" ], [ "443/tcp", "10.27.0.5", "Fleet agent" ] ]) # only what is allowed
    expect(described_class.new(tenant: protected_tenant).outbound_line).to eq("Protected tenants reach the internet by rule only")
    public = described_class.new(tenant: new_tenant!("lb", posture: "public"))
    expect(public.outbound_builtins.map { [ _1.ports, _1.label, _1.detail, _1.note ] }.last)
      .to eq([ "80, 443", "Internet", "public posture", "Web out, for every public tenant" ])
    expect(public.outbound_line).to be_nil
    expect(described_class.new(tenant: nil).outbound_line).to be_nil
    expect(public.outbound_summary).to eq("Every instance in lb reaches DNS, time and the web. Anything else needs a rule.")
    expect(described_class.new(tenant: protected_tenant).outbound_summary).to eq("Every instance in shadetree reaches DNS and time only. Protected tenants reach the internet by rule only: add one per destination.")
    private = described_class.new(tenant: new_tenant!("homealert", posture: "private"))
    expect(private.outbound_builtins.map(&:label)).to eq([ "OPNsense", "10.27.0.5" ])
    expect(private.inbound_builtins.map(&:label)).to eq([ "homealert", "Management network", "Management network" ]) # management SSH whatever the posture
    NetworkSetting.sole.update!(management: {})
    expect(described_class.new(tenant: protected_tenant).inbound_builtins.map(&:label)).to eq([ "shadetree" ]) # no SSH allowed: no row
    shown = described_class.new(tenant: protected_tenant).then { _1.inbound_builtins + _1.outbound_builtins }
    expect(shown.map(&:kind)).not_to include(:block)
  end
end

require "rails_helper"

# What a VM's place on the network means for its access (ACCESS-V3): today's posture rules, the built-in rows from the
# network project's settings, and the posture strip.
RSpec.describe AccessPosture do
  let(:protected_tenant) { new_tenant!("shadetree", posture: "protected") }
  let(:other) { new_tenant!("fleet", posture: "protected") }

  def of(posture) = described_class.new(tenant: new_tenant!("t#{posture}", posture:))

  it "takes sources by posture as AccessRequest::ACCEPTED says, and says why not in one line" do
    legacy = described_class.new(tenant: nil, network: "protected")
    expect(legacy).to have_attributes(legacy?: true, posture: nil, rules_refusal: nil)
    expect(%w[tenant network instance internet].map { legacy.accepts?(_1) }).to all(be(true))

    expect(of("public").source_refusal("internet")).to be_nil
    protected = described_class.new(tenant: protected_tenant)
    expect(protected.source_refusal("tenant", source_tenant: protected_tenant)).to eq("Same tenant: already allowed.")
    expect(protected.source_refusal("tenant", source_tenant: other)).to be_nil
    expect(protected.source_refusal("internet")).to eq("Protected never takes internet traffic. Use the Cloudflare tunnel on lb.")
    expect(protected.source_refusal("elsewhere")).to eq("Protected doesn't take this kind of source.")
    private = of("private")
    expect(private.source_refusal("network")).to eq("Private takes no rules today.")
    expect(private.rules_refusal).to eq("Private takes no rules from other tenants, legacy /24s or the internet today: only the management network's SSH.")
  end

  it "says what each posture implies on its strip" do
    expect(described_class.new(tenant: nil).chips.map(&:text)).to eq([ "Same /24: not filtered", "Inbound: by rule", "Outbound: OPNsense defaults" ])
    expect(of("public").chips.map(&:text)).to eq([ "Inside tenant: open", "Inbound: by rule, internet too", "Outbound: web and rules" ])
    expect(of("protected").chips.map(&:text)).to eq([ "Inside tenant: open", "Inbound: by rule", "Internet inbound: never", "Outbound: web and rules" ])
    expect(of("private").chips.map { [ _1.text, _1.tone ] }).to include([ "Inbound: management SSH only", :no ])
  end

  it "reads the built-in rows from the network project's settings, as its last plan recorded them" do
    posture = described_class.new(tenant: protected_tenant)
    expect(described_class.new(tenant: nil)).to have_attributes(inbound_builtins: [], outbound_builtins: [])
    expect(posture.inbound_builtins.map { [ _1.ports, _1.label, _1.detail ] }).to eq([ [ "Any", "shadetree", "same tenant" ], [ "22/tcp", "Management network", "not read yet" ] ])

    NetworkSetting.create!(management: { "legacy_protected" => { "interface" => "lan", "net" => "10.27.0.0/24" }, "ci_tenant" => { "interface" => "opt20", "net" => "10.27.193.0/28" } },
                           baseline: { "fleet_agent" => { "net" => "10.27.0.5", "port" => "443", "protocol" => "TCP" } }, read_at: Time.current)
    rows = described_class.new(tenant: protected_tenant).inbound_builtins(scope: "every VM")
    expect(rows.map { [ _1.ports, _1.service, _1.label, _1.detail ] }).to eq([ [ "Any", "all ports", "shadetree", "same tenant" ], [ "22/tcp", "ssh · every VM", "Ci tenant", "10.27.193.0/28" ],
                                                                           [ "22/tcp", "ssh · every VM", "Legacy protected /24", "10.27.0.0/24" ] ])
    expect(described_class.new(tenant: protected_tenant).outbound_builtins.map { [ _1.ports, _1.label, _1.note ] })
      .to eq([ [ "53, 123, 4460", "OPNsense", "DNS to the tenant's gateway, and time" ], [ "443/tcp", "10.27.0.5", "Fleet agent" ],
               [ "Any", "Private ranges", "Blocked unless one of your rules allows it: the rest of the homelab, other tenants and the home LAN" ],
               [ "80, 443", "Internet", "Web out: package mirrors and image pulls" ], [ "Any", "Anything else", "Every other destination" ] ])
    NetworkSetting.sole.update!(management: {})
    expect(described_class.new(tenant: protected_tenant).inbound_builtins.last).to have_attributes(label: "No management SSH", detail: "tenant_management is empty")
  end
end

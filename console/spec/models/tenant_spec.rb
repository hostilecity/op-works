require "rails_helper"

# Tenants (ACCESS-SEGMENTS, ADR 0021): the posture ranges in config/console.yml, and each tenant's VLAN and /28.
RSpec.describe Tenant do
  def allocate(project, posture) = ChangeRequest.transaction { described_class.allocate!(project:, posture:) }

  it "takes the posture's next free VLAN ID and /28, with the gateway first and 13 addresses for VMs" do
    a = allocate("fleet", "protected")
    expect(a).to have_attributes(vlan_id: 2701, cidr: "10.27.192.0/28", state: "creating", interface_name: "t_fleet")
    expect(a.gateway.to_s).to eq("10.27.192.1")
    expect(a.pool_range.map(&:to_s)).to eq(%w[10.27.192.2 10.27.192.14])
    b = allocate("shadetree", "protected")
    expect([ b.vlan_id, b.cidr ]).to eq([ 2702, "10.27.192.16/28" ])
    expect(allocate("homealert", "private")).to have_attributes(vlan_id: 2901, cidr: "10.29.192.0/28")
    a.destroy
    expect(allocate("fleet", "public")).to have_attributes(vlan_id: 2801, cidr: "10.28.192.0/28")
    expect(described_class.room).to eq("public" => 98, "protected" => 98, "private" => 98)
  end

  it "reuses what a removed tenant freed, and refuses a second tenant, an unknown project or a full range" do
    allocate("fleet", "protected")
    gone = allocate("shadetree", "protected")
    allocate("homealert", "protected")
    gone.destroy
    expect(allocate("shadetree", "protected")).to have_attributes(vlan_id: 2702, cidr: "10.27.192.16/28")
    expect { allocate("fleet", "private") }.to raise_error(ArgumentError, "fleet already has a tenant")
    expect { allocate("nope", "private") }.to raise_error(ActiveRecord::RecordInvalid)
    expect { allocate("platform", "secret") }.to raise_error(ArgumentError, /secret isn't a posture/)

    posture = Tenants.posture_for("public")
    allow(Tenants).to receive(:posture_for).with("public").and_return(posture.with(vlans: 2801..2801))
    allocate("platform", "public")
    expect { allocate("security", "public") }.to raise_error(ArgumentError, "every public VLAN ID (2801-2801) is taken")
    allow(Tenants).to receive(:posture_for).with("public").and_return(posture.with(vlans: 2801..2802, pool: IPAddr.new("10.28.192.0/28")))
    expect { allocate("security", "public") }.to raise_error(ArgumentError, "10.28.192.0/28 has no free /28")
  end

  it "keeps the platform tenant as protected's /24, ready, with no VLAN" do
    platform = described_class.platform!
    expect(platform).to have_attributes(project: "platform", posture: "protected", cidr: "10.27.0.0/24", vlan_id: nil, platform: true, ready?: true)
    expect(platform.gateway).to be_nil
    expect(platform.pool_range).to be_nil
    expect(described_class.platform!).to eq(platform)
    allow(described_class).to receive(:find_by).with(platform: true).and_return(nil)
    allow(described_class).to receive(:create!).and_raise(ActiveRecord::RecordNotUnique)
    allow(described_class).to receive(:find_by!).with(platform: true).and_return(platform)
    expect(described_class.platform!).to eq(platform)
  end

  it "lists the platform tenant first, then by project" do
    allocate("shadetree", "public")
    allocate("fleet", "protected")
    described_class.platform!
    expect(described_class.ordered.pluck(:project)).to eq(%w[platform fleet shadetree])
  end
end

RSpec.describe Tenants do
  let(:config) { Rails.configuration.x.console }

  def with(tenants)
    allow(config).to receive(:fetch).and_call_original
    allow(config).to receive(:fetch).with(:tenants).and_return(tenants)
  end

  let(:good) do
    { postures: { public: { pool: "10.28.192.0/20", vlans: "2801-2899", parent: "igb2", vswitch: "vSwitch1" },
                  protected: { pool: "10.27.192.0/20", vlans: "2701-2799", parent: "igb1", vswitch: "vSwitch0" },
                  private: { pool: "10.29.192.0/20", vlans: "2901-2999", parent: "igb3", vswitch: "vSwitch2" } },
      platform: { project: "platform", posture: "protected", subnet: "10.27.0.0/24", interface: "lan" } }
  end

  it "accepts the shipped settings: three postures of 256 /28s each, clear of the platform's /24" do
    expect(described_class.check!).to be(true)
    expect(described_class.postures.transform_values { _1.subnets.size }).to eq("public" => 256, "protected" => 256, "private" => 256)
    expect(described_class.platform).to have_attributes(project: "platform", interface: "lan")
  end

  it "refuses missing or extra postures, overlaps, bad ranges and a platform outside the projects" do
    bad = ->(change, message) { with(change.(good.deep_dup)); expect { described_class.check! }.to raise_error(ArgumentError, message) }
    bad.(->(g) { g[:postures].delete(:private); g }, /exactly public, protected, private/)
    bad.(->(g) { g[:postures][:private][:pool] = "10.27.192.0/20"; g }, /pools overlap/)
    bad.(->(g) { g[:postures][:private][:vlans] = "2750-2760"; g }, /VLAN IDs overlap/)
    bad.(->(g) { g[:postures][:private][:pool] = "10.29.192.0/24"; g }, %r{pool: a /20})
    bad.(->(g) { g[:postures][:private][:vlans] = "2999-2901"; g }, /vlans: first-last/)
    bad.(->(g) { g[:postures][:private][:vlans] = "x"; g }, /tenants.private/)
    bad.(->(g) { g[:postures][:private][:parent] = "IGB 3"; g }, /parent: an OPNsense device/)
    bad.(->(g) { g[:postures][:private][:vswitch] = "v switch"; g }, /vswitch: an ESXi vSwitch/)
    bad.(->(g) { g[:platform][:project] = "nope"; g }, /nope isn't a project/)
    bad.(->(g) { g[:platform][:posture] = "open"; g }, /open isn't a posture/)
    bad.(->(g) { g[:postures][:protected][:pool] = "10.27.0.0/20"; g }, /takes in the platform's/)
  end
end

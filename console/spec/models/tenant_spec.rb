require "rails_helper"

# Tenants (ACCESS-SEGMENTS, ADR 0021): the posture ranges in config/console.yml, and each tenant's VLAN and /28.
RSpec.describe Tenant do
  def allocate(project, posture) = described_class.allocate!(project:, posture:)

  # A posture's settings, changed for one example.
  def posture_with(name, **changes)
    changed = Tenants.posture_for(name).with(**changes)
    allow(Tenants).to receive(:posture_for).and_call_original
    allow(Tenants).to receive(:posture_for).with(name).and_return(changed)
  end

  it "takes the posture's next free VLAN ID and /28, with the gateway first and 13 addresses for VMs" do
    a = allocate("fleet", "protected")
    expect(a).to have_attributes(vlan_id: 2701, cidr: "10.27.192.0/28", state: "creating", interface_name: "t_fleet")
    expect(a.gateway.to_s).to eq("10.27.192.1")
    expect(a.pool_range.map(&:to_s)).to eq(%w[10.27.192.2 10.27.192.14])
    expect(a.network.include?(IPAddr.new("10.27.192.9"))).to be(true)
    b = allocate("shadetree", "protected")
    expect([ b.vlan_id, b.cidr ]).to eq([ 2702, "10.27.192.16/28" ])
    expect(allocate("homealert", "private")).to have_attributes(vlan_id: 2901, cidr: "10.29.192.0/28")
    a.destroy
    expect(allocate("fleet", "public")).to have_attributes(vlan_id: 2801, cidr: "10.28.192.0/28")
    expect(described_class.room).to eq("public" => 98, "protected" => 98, "private" => 98)
  end

  it "reuses what a removed tenant freed, and refuses the platform project, a second tenant or an unknown project" do
    allocate("fleet", "protected")
    gone = allocate("shadetree", "protected")
    allocate("homealert", "protected")
    gone.destroy
    expect(allocate("shadetree", "protected")).to have_attributes(vlan_id: 2702, cidr: "10.27.192.16/28")
    expect { allocate("fleet", "private") }.to raise_error(ArgumentError, "fleet already has a tenant")
    expect { allocate("platform", "private") }.to raise_error(ArgumentError, "platform is the platform tenant already")
    expect { allocate("nope", "private") }.to raise_error(ActiveRecord::RecordInvalid)
    expect { allocate("fleet", "secret") }.to raise_error(ArgumentError, /fleet already has a tenant|secret isn't a posture/)
  end

  it "refuses when the posture's VLAN IDs or /28s are used up" do
    posture_with("public", vlans: 2801..2801)
    allocate("fleet", "public")
    expect { allocate("shadetree", "public") }.to raise_error(ArgumentError, "every public VLAN ID (2801-2801) is taken")
    posture_with("public", vlans: 2801..2802, pool: IPAddr.new("10.28.192.0/28")) # a one-/28 pool, which config refuses
    expect { allocate("shadetree", "public") }.to raise_error(ArgumentError, "10.28.192.0/28 has no free /28")
  end

  it "won't hold a row without a VLAN, or a platform row with one" do
    expect { described_class.create!(project: "fleet", posture: "public", subnet: "10.28.192.0/28", state: "ready") }.to raise_error(ActiveRecord::RecordInvalid)
    expect { described_class.insert!({ project: "fleet", posture: "public", subnet: "10.28.192.0/28", state: "ready" }) }.to raise_error(ActiveRecord::StatementInvalid, /tenants_vlan_and_28/)
  end

  it "keeps the platform tenant as protected's /24, ready, with no VLAN, even when two callers race" do
    platform = described_class.platform!
    expect(platform).to have_attributes(project: "platform", posture: "protected", cidr: "10.27.0.0/24", vlan_id: nil, platform: true, ready?: true)
    expect([ platform.gateway, platform.pool_range ]).to eq([ nil, nil ])
    expect(described_class.platform!).to eq(platform)
    # A second caller that didn't see the row: its insert fails on the index, and it finds the first one's row.
    allow(described_class).to receive(:find_by).and_call_original
    allow(described_class).to receive(:find_by).with(platform: true).and_return(nil)
    expect(ChangeRequest.transaction { described_class.platform! }).to eq(platform)
    expect(described_class.count).to eq(1)
    described_class.delete_all
    allow(Tenants).to receive(:platform).and_return(Tenants.platform.with(project: "nope"))
    expect { described_class.platform! }.to raise_error(ActiveRecord::RecordInvalid, /Project is not included/)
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
  let(:good) do
    { postures: { public: { pool: "10.28.192.0/20", vlans: "2801-2899", parent: "igb2", vswitch: "vSwitch1" },
                  protected: { pool: "10.27.192.0/20", vlans: "2701-2799", parent: "igb1", vswitch: "vSwitch0" },
                  private: { pool: "10.29.192.0/20", vlans: "2901-2999", parent: "igb3", vswitch: "vSwitch2" } },
      platform: { project: "platform", posture: "protected", subnet: "10.27.0.0/24", interface: "lan" },
      reserved: { subnets: %w[10.28.0.0/24 10.27.70.0/24], vlans: [ 70, 140 ] } }
  end

  def with(tenants, projects: nil)
    allow(config).to receive(:fetch).and_call_original
    allow(config).to receive(:fetch).with(:tenants).and_return(tenants)
    allow(config).to receive(:fetch).with(:projects).and_return(projects) if projects
  end

  it "accepts the shipped settings: three postures of 256 /28s each, clear of the platform's /24 and the reserved ones" do
    expect(described_class.check!).to be(true)
    expect(described_class.postures.transform_values { _1.subnets.size }).to eq("public" => 256, "protected" => 256, "private" => 256)
    expect(described_class.platform).to have_attributes(project: "platform", interface: "lan")
    expect(described_class.reserved[:vlans]).to eq([ 70, 140 ])
    with(good.except(:reserved))
    expect(described_class.check!).to be(true)
  end

  {
    "a posture missing" => [ ->(g) { g[:postures].delete(:private) }, /exactly public, protected, private/ ],
    "pools overlapping" => [ ->(g) { g[:postures][:private][:pool] = "10.27.192.0/20" }, /pools overlap/ ],
    "VLAN IDs overlapping" => [ ->(g) { g[:postures][:private][:vlans] = "2750-2760" }, /VLAN IDs overlap/ ],
    "a pool that isn't a /20" => [ ->(g) { g[:postures][:private][:pool] = "10.29.192.0/24" }, %r{pool: an IPv4 /20} ],
    "a pool off its boundary" => [ ->(g) { g[:postures][:private][:pool] = "10.29.193.0/20" }, /isn't on a \/20 boundary \(10.29.192.0\/20\)/ ],
    "an IPv6 pool" => [ ->(g) { g[:postures][:private][:pool] = "fd00::/20" }, %r{pool: an IPv4 /20} ],
    "a backwards range" => [ ->(g) { g[:postures][:private][:vlans] = "2999-2901" }, /vlans: first-last/ ],
    "a range with no end" => [ ->(g) { g[:postures][:private][:vlans] = "2901-" }, /vlans: first-last/ ],
    "a single VLAN" => [ ->(g) { g[:postures][:private][:vlans] = "2901" }, /vlans: first-last/ ],
    "a bad parent" => [ ->(g) { g[:postures][:private][:parent] = "IGB 3" }, /parent: an OPNsense device/ ],
    "a bad vSwitch" => [ ->(g) { g[:postures][:private][:vswitch] = "v switch" }, /vswitch: an ESXi vSwitch/ ],
    "a missing setting" => [ ->(g) { g[:postures][:private].delete(:vswitch) }, /config\/console.yml tenants.private: key not found/ ],
    "a platform that isn't a project" => [ ->(g) { g[:platform][:project] = "nope" }, /nope isn't a project/ ],
    "a platform posture that isn't one" => [ ->(g) { g[:platform][:posture] = "open" }, /open isn't a posture/ ],
    "a platform subnet that isn't a /24" => [ ->(g) { g[:platform][:subnet] = "10.27.0.0/23" }, /platform.subnet: an IPv4 \/24/ ],
    "a pool over the platform's /24" => [ ->(g) { g[:postures][:protected][:pool] = "10.27.0.0/20" }, /takes in the platform's/ ],
    "a pool over a reserved /24" => [ ->(g) { g[:postures][:protected][:pool] = "10.27.64.0/20" }, %r{takes in reserved 10.27.70.0/24} ],
    "a range over a reserved VLAN" => [ ->(g) { g[:postures][:protected][:vlans] = "100-199" }, /take in reserved VLAN 140/ ]
  }.each do |what, (change, message)|
    it "refuses #{what}" do
      g = good.deep_dup
      change.(g)
      with(g)
      expect { described_class.check! }.to raise_error(ArgumentError, message)
    end
  end

  it "refuses project names that make bad or clashing tenant names" do
    with(good, projects: %w[platform Fleet])
    expect { described_class.check! }.to raise_error(ArgumentError, /Fleet: lower case letters/)
    with(good, projects: %w[platform a-b a_b])
    expect { described_class.check! }.to raise_error(ArgumentError, /a_b: lower case/)
    with(good, projects: %w[platform a-b ab-])
    expect(described_class.check!).to be(true)
    allow(Projects).to receive(:vm).and_return(%w[platform a-b])
    allow(described_class).to receive(:check!).and_call_original
    stub_const("Tenants::PROJECT_NAME", /\A[a-z_-]+\z/)
    allow(Projects).to receive(:vm).and_return(%w[platform a-b a_b])
    expect { described_class.check! }.to raise_error(ArgumentError, /two names become one tenant name/)
  end
end

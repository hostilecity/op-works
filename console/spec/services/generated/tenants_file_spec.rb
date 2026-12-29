require "rails_helper"

# The generated tenants file (ACCESS-SEGMENTS, ADR 0021 section 5).
RSpec.describe Generated::TenantsFile do
  it "writes each new tenant by name, its interface only once assigned, and never a legacy one" do
    b = Tenant.allocate!(name: "shadetree", posture: "public")
    a = Tenant.allocate!(name: "fleet", posture: "protected")
    a.update!(interface_identifier: "opt9", state: "ready")
    file = described_class.for(Tenant.all)
    expect(file.path).to eq("tf-config/generated/tenants.tfvars")
    expect(file.declarations).to eq([])
    expect(file.content).to start_with(Generated::Header::FIRST_LINE)
    expect(Generated::Header.state(file.content)).to eq(:intact)
    expect(file.body).to include(<<~HCL)
      tenants = {
        "fleet" = {
          name      = "t_fleet"
          posture   = "protected"
          vlan      = 2701
          subnet    = "10.27.192.0/28"
          gateway   = "10.27.192.1"
          pool      = ["10.27.192.2", "10.27.192.14"]
          parent    = "igb1"
          vswitch   = "vSwitch0"
          interface = "opt9"
        }

        "shadetree" = {
          name    = "t_shadetree"
          posture = "public"
    HCL
    expect(file.body.scan("interface =").size).to eq(1)
    expect(b.reload.interface_identifier).to be_nil
    expect(described_class.new(entries: []).body).to end_with("tenants = {}\n")
  end

  # What a later step writes, and this one reads (TENANT-RAILS, ADR 0026).
  it "writes a rail under its own key, with its tenant and its alias" do
    tenant = new_tenant!("shop", vlan_id: 2701, subnet: "10.27.192.0/28", interface_identifier: "opt9")
    rail = TenantRail.new(tenant:, key: "shop/private", posture: "private", vlan_id: 2901, subnet: "10.29.192.0/28", state: "ready")
    file = described_class.of([ rail, tenant.rail ])
    expect(file.body.lines.map(&:strip)).to include("interface = \"opt9\"", '"shop/private" = {', 'tenant  = "shop"', 'name    = "t_shop_private"', %(alias   = "#{rail.alias_name}"), 'posture = "private"', "vlan    = 2901")
    expect(file.body.scan(/^  ("\S+) = {$/).flatten).to eq([ '"shop"', '"shop/private"' ])
    expect(file.body.scan("tenant ").size).to eq(1)
    expect(described_class.new(entries: JSON.parse(file.entries.to_json).map(&:symbolize_keys)).content).to eq(file.content)
    entry = file.entries.last
    [ { key: "shop/public" }, { key: "ci/private" }, { key: "shop" }, { alias: nil } ].each { |bad| expect { described_class.new(entries: [ entry.merge(bad) ]) }.to raise_error(ArgumentError, /not a rail of shop's/) }
  end

  it "refuses an interface that isn't optN, or a key that isn't a new tenant's name" do
    entry = { tenant: "fleet", name: "t_fleet", interface: "lan" }
    expect { described_class.new(entries: [ entry ]) }.to raise_error(ArgumentError, /optN/)
    expect { described_class.new(entries: [ entry.merge(interface: nil, tenant: "Fleet") ]) }.to raise_error(ArgumentError, /not a new tenant's name/)
    expect { described_class.new(entries: [ entry.merge(interface: nil, tenant: "legacy/fleet") ]) }.to raise_error(ArgumentError, /not a new tenant's name/)
  end

  it "is a file the writer accepts and never deletes" do
    root = Pathname(Dir.mktmpdir)
    FileUtils.mkdir_p(root.join("tf-config/generated"))
    writer = Generated::Writer.new(root)
    writer.write(described_class.new(entries: []))
    expect(root.join(described_class::PATH).read).to end_with("tenants = {}\n")
    expect { writer.delete(described_class::PATH) }.to raise_error(Generated::Refused, /never deletes/)
  ensure
    FileUtils.rm_rf(root)
  end
end

require "rails_helper"

# Which instances main has on a rail, by the files of the tenant's root (RAILS-ADD-DROP).
RSpec.describe Runs::RailFiles do
  let(:root) { Pathname(Dir.mktmpdir) }
  let(:public_rail) { TenantRail.new(key: "shop/public", posture: "public") }
  let(:first_rail) { TenantRail.new(key: "shop", posture: "protected") }

  after { FileUtils.rm_rf(root) }

  def file!(name, *networks) = root.join(name).write(networks.map { |network| %(module "x" {\n  source = "../../modules/vm"\n#{"  network_id = #{network}\n" if network}}\n) }.join)

  def on(rail) = described_class.new(root).on(rail)

  it "tells the instances on it from those elsewhere, and from those that don't say" do
    file!("a.tf", "module.placement.rail_network_ids.public")
    file!("b.tf", 'module.placement.rail_network_ids["public"] # theirs')
    file!("c.tf", "module.placement.rail_network_ids.private")
    file!("d.tf", "module.placement.tenant_network_id")
    file!("e.tf", "local.somewhere")
    file!("f.tf", nil)
    file!("g.tf", "module.placement.rail_network_ids.private", "module.placement.rail_network_ids.public")
    file!("i.tf", "module.placement.network_ids.protected")
    file!("j.tf", 'module.placement.network_ids["public"]')
    root.join("k.tf").write("/* once\nmodule \"x\" {\n  source = \"../../modules/vm\"\n  network_id = module.placement.rail_network_ids.public\n}\n*/\n")
    root.join("l.tf").write("/* a */\nmodule \"x\" {\n  source = \"../../modules/vm\"\n  network_id = module.placement.rail_network_ids.public\n}\n/* b */\n")
    root.join("providers.tf").write("# modules/vm\"\nvariable \"x\" {}\n")
    File.symlink(root.join("a.tf"), root.join("h.tf"))
    expect(on(public_rail)).to eq([ %w[a.tf b.tf g.tf l.tf], %w[e.tf f.tf h.tf] ])
    expect(on(first_rail)).to eq([ %w[d.tf], %w[e.tf f.tf h.tf] ])
  end

  it "finds none where there is no folder" do
    expect(described_class.new(root.join("none")).on(public_rail)).to eq([ [], [] ])
  end
end

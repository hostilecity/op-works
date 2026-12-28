require "rails_helper"

# A tenant's networks (TENANT-RAILS, ADR 0026): each tenant has the one that its own columns say, which are what counts.
RSpec.describe TenantRail do
  let(:tenant) { new_tenant!("shop-web", interface_identifier: "opt9") }

  def said(row) = row.attributes.slice(*described_class::COLUMNS)

  it "names a tenant's first network as it always was, and any other after its posture too" do
    expect(tenant.rail).to have_attributes(long_key?: false, tenant_name: "shop-web", interface_name: "t_shop_web", alias_name: "opw_t_shop_web")
    long = described_class.new(key: "shop-web/public", posture: "public", subnet: "10.28.192.0/28")
    expect(long).to have_attributes(long_key?: true, tenant_name: "shop-web", interface_name: "t_shop_web_public", alias_name: match(/\Aopw_shop_web_public_\h{6}\z/), cidr: "10.28.192.0/28",
                                    gateway_cidr: "10.28.192.1/28", pool_range: [ IPAddr.new("10.28.192.2"), IPAddr.new("10.28.192.14") ])
  end

  it "has names that OPNsense, the modules and the host root take, at their longest" do
    long = described_class.new(key: "#{'a' * 24}/protected", posture: "protected")
    expect(long.key).to match(described_class::KEY)
    expect(long.interface_name).to match(Integrations::Opnsense::NAME)
    expect(long.alias_name).to match(Generated::AccessFile::ALIAS)
    patterns = %w[modules/tenant/variables.tf projects/host/variables.tf].map { |file| Rails.root.join("../tf-config", file).read.scan(/regex\("(\^(?:t|opw)_[^"]+)"/).flatten.map { Regexp.new(_1) } }
    expect(patterns.map(&:size)).to eq([ 2, 1 ])
    expect([ long.interface_name, long.alias_name ].zip(patterns.first)).to all(satisfy { |name, pattern| pattern.match?(name) })
    expect(patterns.last.first).to match(long.interface_name)
    [ "a" * 25, "shop/dmz", "shop/", "/public", "legacy/shop", "shop/public/x", "Shop" ].each { expect(_1).not_to match(described_class::KEY) }
  end

  it "follows the tenant's columns, and goes with it" do
    expect(said(tenant.rails.sole)).to eq(said(tenant.rail)).and include("key" => "shop-web", "interface_identifier" => "opt9", "state" => "ready")
    tenant.update!(state: "deleting", interface_identifier: nil)
    expect(said(tenant.rails.sole)).to include("interface_identifier" => nil, "state" => "deleting")
    expect { tenant.update!(note: "x") }.not_to(change { tenant.rails.sole.updated_at })
    tenant.destroy!
    expect(described_class.count).to eq(0)
    expect(Tenant.find_by!(key: "legacy/fleet").tap { _1.update!(note: "x") }.rails).to be_empty
  end

  it "fills in what the version before wrote while a deploy replaced it: a tenant made, one whose interface came, and one deleted" do
    tenant
    Tenant.insert!({ key: "ci", name: "ci", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "creating", root: "tf-config/tenants/ci", state_prefix: "tenants/ci" })
    Tenant.where(id: tenant.id).update_all(interface_identifier: "opt12", vlan_device: "vlan03")
    expect(described_class.pluck(:key)).to eq([ "shop-web" ])
    # What counts is right before it is filled in.
    expect(Tenant.find_by!(key: "ci").rail).to have_attributes(posture: "public", vlan_id: 2801, state: "creating")
    expect(tenant.reload.rail.interface_identifier).to eq("opt12")

    RecoverInterruptedRunsJob.perform_now
    expect(Tenant.networked.order(:key).map { |t| said(t.rails.sole) }).to eq(Tenant.networked.order(:key).map { said(_1.rail) })
    expect(described_class.fill_in!).to eq(0) # nothing left to do
    Tenant.where(key: "ci").delete_all
    expect(described_class.pluck(:key)).to eq([ "shop-web" ])
  end

  it "knows the posture of a rail that is there, by its key" do
    tenant
    described_class.create!(tenant:, key: "shop-web/private", posture: "private", vlan_id: 2950, subnet: "10.29.200.0/28", state: "ready")
    expect(described_class.postures(%w[shop-web shop-web/private shop-web/public ci])).to eq("shop-web" => "protected", "shop-web/private" => "private")
    expect(AccessPosture.refused("private", [ { "from" => "tenant", "source" => "shop-web" }, { "from" => "tenant", "source" => "shop-web/private" } ]).map { _1["source"] }).to eq([ "shop-web/private" ])
    expect(described_class.keys_of("shop")).to eq(%w[shop shop/public shop/protected shop/private])
    expect(described_class.names_of("shop-web")).to eq(%w[t_shop_web t_shop_web_public t_shop_web_protected t_shop_web_private])
  end

  it "keeps the names of tenants' networks from new tenants, and from none that is there" do
    %w[shop-public shop-protected shop-private].each { |name| expect { new_tenant!(name) }.to raise_error(ActiveRecord::RecordInvalid, /reserved/) }
    expect(new_tenant!("public-web")).to be_persisted
    Tenant.insert!({ key: "old-public", name: "old-public", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "ready", root: "tf-config/tenants/old-public", state_prefix: "tenants/old-public" })
    expect(Tenant.find_by!(key: "old-public").update(note: "x")).to be(true)
  end
end

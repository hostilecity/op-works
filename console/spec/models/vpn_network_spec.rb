require "rails_helper"

# The owner's VPN as a source of inbound rules (VPN-NETWORK): offered once its interface is in the network project's settings, and never a
# network that anything else has.
RSpec.describe VpnNetwork do
  let(:operator) { create(:operator) }
  let!(:shop) { new_tenant!("shop", posture: "protected") }
  let!(:web) { placed_vm!("shop", "web-1") }

  before { exposed!(web, "https") }

  def set!(interface = "opt20") = NetworkSetting.create!(management: {}, baseline: {}, vpn_interface: interface, read_at: Time.current)

  def read(interfaces) = NetworkSetting.record!(Runs::TerraformPlan.new({ "variables" => { "network_interfaces" => { "value" => interfaces } } })).vpn_interface

  def request(operation, tenant: shop, **params) = TenantAccessRequest.new(tenant:, operation:, params:)

  def let_in = request("add_rule", source: "network:vpn", targets: [ "web-1/https" ])

  it "is there once a plan of main has its own interface, never a group's or something else's" do
    expect(described_class).not_to be_offered
    expect(read({ "public" => "opt1", "vpn" => "opt20" })).to eq("opt20")
    expect(described_class).to be_offered
    [ "wireguard", "openvpn", "lan", "opt", "opt20 ", "opt20\nx", "", nil, [ "opt20" ] ].each { |other| expect(read({ "vpn" => other })).to be_nil, other.inspect }
    [ {}, nil, "opt20" ].each { |none| expect(read(none)).to be_nil }
    expect(described_class).not_to be_offered
  end

  # The review of #779: tenants have most of the numbers.
  it "isn't offered while its interface is a tenant's, also one that got the number later" do
    set!
    expect(described_class).to be_offered
    lab = railed_tenant!("lab", "protected", "private", interfaces: { "protected" => "opt21", "private" => "opt22" })
    expect(described_class).to be_offered
    lab.all_rails.last.update_columns(interface_identifier: "opt20")
    expect(described_class).not_to be_offered
    expect(let_in.tap(&:validate).errors.full_messages).to eq([ "The VPN's interface isn't set yet" ])
    lab.all_rails.last.update_columns(interface_identifier: "opt22")
    shop.update_columns(interface_identifier: "opt20")
    expect(described_class).not_to be_offered
  end

  it "says why on a private rail of a tenant with others, with nothing to move" do
    set!
    lab = railed_tenant!("lab", "protected", "private")
    { "app-1" => "protected", "db-1" => "private" }.each { |name, rail| exposed!(on_rail!(lab, name, rail), "https") }
    ask = ->(name) { request("add_rule", tenant: lab, source: "network:vpn", targets: [ "#{name}/https" ]).tap(&:validate).errors.full_messages }
    expect(ask.("app-1")).to eq([])
    expect(ask.("db-1")).to eq([ "Instance db-1 is on the private rail. Private takes only protected tenants" ])
  end

  it "is a rule's source like any network's, in a file that names no subnet of it" do
    expect([ let_in.valid?, let_in.tap(&:validate).errors.full_messages ]).to eq([ false, [ "The VPN's interface isn't set yet" ] ])
    set!
    change = let_in.submit!(actor: operator)
    expect(change&.title).to eq("Allow VPN into shop")
    state = change.files.first.dig("tenant_access", "state")
    expect(state["rules"].sole).to include("from" => "network", "source" => "vpn")
    expect(Generated::TenantAccessFile.new(tenant: "shop", state:).body).to include('from = "network", source = "vpn", targets = [{ id =')
    change.update_columns(state: "applied", merge_sha: "e" * 40, merged_at: Time.current)
    rule = state["rules"].sole
    expect(TenantAccessRequest.source_label(rule)).to eq("VPN")
    expect(let_in.tap(&:validate).errors.full_messages.first).to include("VPN")
    expect(TenantRules.new(tenant: shop.reload).inbound.first).to have_attributes(kind: :network, label: "VPN", detail: "every device on it", status: :active)
    expect(NetworkCard.new(instance: web.reload).ports.first.sources.map { _1.row.label }).to eq(%w[VPN])
    # Its settings gone, the rule stays and can still go.
    NetworkSetting.delete_all
    expect(request("remove_rule", id: rule["id"]).submit!(actor: operator).title).to eq("Remove VPN's rule in shop")
  end

  it "reaches public and protected instances, never private ones" do
    set!
    { "public" => [ "lab", [] ], "private" => [ "vault", [ "Private takes only protected tenants" ] ] }.each do |posture, (name, errors)|
      tenant = new_tenant!(name, posture:)
      exposed!(placed_vm!(name, "#{name}-1"), "https")
      form = request("add_rule", tenant:, source: "network:vpn", targets: [ "#{name}-1/https" ])
      expect(form.tap(&:validate).errors.full_messages).to eq(errors)
      expect(TenantRules.new(tenant:).source_refusal("network", source: "vpn")).to eq(errors.first&.then { "#{_1}." })
      state = { "tenant" => name, "vms" => { "#{name}-1" => { "host" => "#{name}-1.example.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } }, "rules" => [ { "id" => "r000001", "from" => "network", "source" => "vpn", "targets" => [ { "id" => "t000001", "vm" => "#{name}-1", "port" => "https" } ] } ] }
      written = -> { Generated::TenantAccessFile.new(tenant: name, state:).body }
      errors.empty? ? expect(written.()).to(include("vpn")) : expect(&written).to(raise_error(ArgumentError, /private/i))
    end
  end

  it "is no network of an instance's: nothing else offers it or takes it" do
    set!
    expect(Generated::InstanceFile.networks.keys + Generated::InstanceFile::PLACEMENT_NETWORKS + Tenants::POSTURES).not_to include("vpn")
    values = { tenant: "legacy/fleet", name: "web-9", network: "vpn", num_cpus: 1, memory_mb: 2048, disk_gb: 40, guest_id: "debian11_64Guest", image_ovf: "/rails/storage/images/d.ova" }
    expect { Generated::InstanceFile.new(**values).body }.to raise_error(ArgumentError, 'unknown network "vpn"')
    legacy = { "network" => "protected", "host" => "lb.example.net", "exposures" => { "web" => { "ports" => [ "80" ], "protocol" => "TCP" } }, "egress" => [] }
    expect { Generated::AccessFile.new(name: "lb", state: legacy.merge("grants" => [ { "id" => "g000001", "exposure" => "web", "from" => "network", "source" => "vpn" } ])).body }.to raise_error(ArgumentError, /source must be one of/)
    on_it = { "id" => "r000001", "from" => "instance", "source" => "lb", "source_host" => "lb.example.net", "source_network" => "vpn", "targets" => [ { "id" => "t000001", "vm" => "web-1", "port" => "https" } ] }
    vms = { "web-1" => { "host" => "web-1.example.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } }
    expect { Generated::TenantAccessFile.new(tenant: "shop", state: { "tenant" => "shop", "vms" => vms, "rules" => [ on_it ] }).body }.to raise_error(ArgumentError, /source network must be one of public, protected, private/)
    expect(request("add_rule", source: "network:dmz", targets: [ "web-1/https" ]).tap(&:validate).errors.full_messages).to eq([ "Dmz isn't a legacy /24" ])
  end

  it "says that what is open to it may last once its rule goes, as its addresses aren't known here" do
    web.update!(ipv4: "198.51.100.5")
    vms = { "web-1" => { "host" => "web-1.example.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } }
    tenant_file!("shop", { "vms" => vms, "rules" => [ { "id" => "r000001", "from" => "network", "source" => "vpn", "targets" => [ { "id" => "t000001", "vm" => "web-1", "port" => "https" } ] } ] })
    change = request("remove_rule", id: "r000001").submit!(actor: operator)
    expect(RailClosing.of(change)).to eq("pairs" => [], "lasts" => true, "some" => true)
  end
end

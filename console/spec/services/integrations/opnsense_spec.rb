require "rails_helper"

# The worker's OPNsense calls for a tenant's interface (ACCESS-SEGMENTS, ADR 0021 section 5), as 26.7.7 answered them in
# ACCESS-SEGMENTS-SPIKE (2026-12-11).
RSpec.describe Integrations::Opnsense do
  let(:url) { "https://opnsense.lan" }
  let(:client) { described_class.new(settings: { "url" => url }, credential: "key:secret") }
  let(:auth) { { "Authorization" => "Basic #{Base64.strict_encode64('key:secret')}" } }

  def rows(*rows) = { status: 200, body: { rows:, rowCount: rows.size }.to_json }

  def row(identifier, name, device, cidr, lock: "1") = { "identifier" => identifier, "descr" => name, "if" => device, "ipaddr" => cidr, "lock" => lock }

  let(:legacy) { [ row("lan", "PROTECTED", "igb1", "10.27.0.1/24", lock: "0"), row("opt3", "CAMERA", "vlan0.70", "10.27.70.1/24", lock: "0") ] }

  def assignments(*extra) = stub_request(:get, "#{url}/api/interfaces/assignment/search_item?current=1&rowCount=-1").with(headers: auth).to_return(rows(*legacy, *extra))

  it "finds a tenant's VLAN device by parent and tag" do
    stub_request(:get, "#{url}/api/interfaces/vlan_settings/search_item?current=1&rowCount=-1")
      .to_return(rows({ "if" => "igb1", "tag" => "70", "vlanif" => "vlan0.70" }, { "if" => "igb3", "tag" => "2901", "vlanif" => "vlan05" }))
    expect(client.vlan_device(parent: "igb3", tag: 2901)).to eq("vlan05")
    expect(client.vlan_device(parent: "igb1", tag: 2901)).to be_nil
  end

  it "assigns the interface with its gateway address, applies it, and returns OPNsense's identifier" do
    assignments
    add = stub_request(:post, "#{url}/api/interfaces/assignment/add_item")
      .with(body: { interface: { if: "vlan05", descr: "t_homealert", enable: "1", type4: "staticv4", ipaddr: "10.29.192.1/28" } }.to_json)
      .to_return(status: 200, body: { result: "saved", uuid: "opt9" }.to_json)
    apply = stub_request(:post, "#{url}/api/interfaces/assignment/reconfigure").to_return(status: 200, body: { status: "ok" }.to_json)
    expect(client.assign!(device: "vlan05", name: "t_homealert", cidr: "10.29.192.1/28")).to eq("opt9")
    expect(add).to have_been_requested.once
    expect(apply).to have_been_requested.once
  end

  it "returns one already assigned as asked, and refuses one that differs or a device in use, changing nothing" do
    assignments(row("opt9", "t_homealert", "vlan05", "10.29.192.1/28"), row("opt8", "t_fleet", "vlan04", "10.27.192.1/28"))
    expect(client.assign!(device: "vlan05", name: "t_homealert", cidr: "10.29.192.1/28")).to eq("opt9")
    expect { client.assign!(device: "vlan06", name: "t_homealert", cidr: "10.29.192.1/28") }.to raise_error(described_class::Refused, /assigned already, to vlan05/)
    expect { client.assign!(device: "vlan04", name: "t_shadetree", cidr: "10.28.192.1/28") }.to raise_error(described_class::Refused, /vlan04 is assigned already, as t_fleet/)
    expect(a_request(:post, /assignment/)).not_to have_been_made
  end

  it "refuses names, devices and addresses that aren't a tenant's before sending anything" do
    expect { client.assign!(device: "igb1", name: "t_x", cidr: "10.0.0.1/28") }.to raise_error(described_class::Refused, /isn't a VLAN device/)
    expect { client.assign!(device: "vlan05", name: "PROTECTED", cidr: "10.0.0.1/28") }.to raise_error(described_class::Refused, /isn't a tenant's interface name/)
    expect { client.assign!(device: "vlan05", name: "t_x", cidr: "10.0.0.1") }.to raise_error(described_class::Refused, %r{isn't an address/prefix})
    expect(a_request(:any, /opnsense/)).not_to have_been_made
  end

  it "says why OPNsense didn't save, and what it answered when it refused the key or failed" do
    assignments
    stub_request(:post, "#{url}/api/interfaces/assignment/add_item").to_return(status: 200, body: { result: "failed", validations: { "interface.if" => "A value is required." } }.to_json)
    expect { client.assign!(device: "vlan05", name: "t_x", cidr: "10.0.0.1/28") }.to raise_error(described_class::Refused, /didn't save t_x: .*A value is required/)
    stub_request(:get, %r{/assignment/search_item}).to_return(status: 403)
    expect { client.assignments }.to raise_error(described_class::Refused, /refused the key .* Interfaces: Assignments/)
    stub_request(:get, %r{/assignment/search_item}).to_return(status: 500)
    expect { client.assignments }.to raise_error(described_class::Refused, /HTTP 500/)
    stub_request(:get, %r{/assignment/search_item}).to_return(status: 200, body: "<html>")
    expect { client.assignments }.to raise_error(described_class::Refused, /isn't JSON/)
    stub_request(:get, %r{/assignment/search_item}).to_return(status: 200, body: "[]")
    expect { client.assignments }.to raise_error(described_class::Refused, /isn't an object/)
    stub_request(:get, %r{/assignment/search_item}).to_return(status: 200, body: "{}")
    expect { client.assignments }.to raise_error(described_class::Refused, /had no rows/)
  end

  it "verifies a hand assignment and names what differs" do
    assignments(row("opt9", "t_homealert", "vlan05", "10.29.192.9/28"))
    expect(client.verify(device: "vlan05", name: "t_homealert", cidr: "10.29.192.1/28")).to eq([ false, "its address is 10.29.192.9/28, not 10.29.192.1/28" ])
    expect(client.verify(device: "vlan05", name: "t_other", cidr: "10.29.192.1/28")).to eq([ false, "no interface is described t_other" ])
    expect(client.verify(device: "vlan05", name: "t_homealert", cidr: "10.29.192.9/28")).to eq([ true, "opt9" ])
  end

  it "unassigns a tenant's interface: unlocks it, deletes it by identifier and applies; nothing for one that's gone" do
    assignments(row("opt9", "t_homealert", "vlan05", "10.29.192.1/28"))
    unlock = stub_request(:post, "#{url}/api/interfaces/assignment/set_item/opt9").with(body: { interface: { lock: "0" } }.to_json).to_return(status: 200, body: { result: "saved" }.to_json)
    delete = stub_request(:post, "#{url}/api/interfaces/assignment/del_item/opt9").to_return(status: 200, body: { result: "deleted" }.to_json)
    stub_request(:post, "#{url}/api/interfaces/assignment/reconfigure").to_return(status: 200, body: "{}")
    expect(client.unassign!(name: "t_homealert")).to be(true)
    expect([ unlock, delete ]).to all(have_been_requested.once)
    expect(client.unassign!(name: "t_gone")).to be(false)
    stub_request(:post, "#{url}/api/interfaces/assignment/del_item/opt9").to_return(status: 200, body: { result: "not found" }.to_json)
    expect { client.unassign!(name: "t_homealert") }.to raise_error(described_class::Refused, /didn't remove t_homealert: not found/)
    assignments(row("lan", "t_sneaky", "igb1", "10.27.0.1/24"))
    expect { client.unassign!(name: "t_sneaky") }.to raise_error(described_class::Refused, /isn't a tenant's interface \(optN\)/)
  end

  it "adds and removes only the tenant's interface in Kea's list, keeping the hand-made ones" do
    kea = ->(selected) { { dhcpv4: { general: { interfaces: %w[lan opt1 opt3 opt9].to_h { [ _1, { value: _1, selected: selected.include?(_1) ? 1 : 0 } ] } } } }.to_json }
    stub_request(:get, "#{url}/api/kea/dhcpv4/get").to_return({ status: 200, body: kea.(%w[lan opt3]) }, { status: 200, body: kea.(%w[lan opt3 opt9]) })
    set = stub_request(:post, "#{url}/api/kea/dhcpv4/set").to_return(status: 200, body: { result: "saved" }.to_json)
    stub_request(:post, "#{url}/api/kea/service/reconfigure").to_return(status: 200, body: "{}")
    expect(client.kea_serve!("opt9")).to be(true)
    expect(a_request(:post, "#{url}/api/kea/dhcpv4/set").with(body: { dhcpv4: { general: { interfaces: "lan,opt3,opt9" } } }.to_json)).to have_been_made
    expect(client.kea_serve!("opt9")).to be(false) # already in the list
    expect(client.kea_stop!("opt9")).to be(true)
    expect(a_request(:post, "#{url}/api/kea/dhcpv4/set").with(body: { dhcpv4: { general: { interfaces: "lan,opt3" } } }.to_json)).to have_been_made
    expect(set).to have_been_requested.twice
    expect { client.kea_serve!("lan") }.to raise_error(described_class::Refused, /never changes another/)
    stub_request(:post, "#{url}/api/kea/dhcpv4/set").to_return(status: 200, body: { result: "failed" }.to_json)
    expect { client.kea_stop!("opt9") }.to raise_error(described_class::Refused, /didn't save Kea's interfaces/)
    stub_request(:get, "#{url}/api/kea/dhcpv4/get").to_return(status: 200, body: "{}")
    expect { client.kea_serve!("opt9") }.to raise_error(described_class::Refused, /no general section/)
  end
end

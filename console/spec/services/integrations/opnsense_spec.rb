require "rails_helper"

# The worker's OPNsense calls for a tenant's interface (ACCESS-SEGMENTS, ADR 0021 section 5), as 26.7.7 answered them in
# ACCESS-SEGMENTS-SPIKE (2026-12-11).
RSpec.describe Integrations::Opnsense do
  let(:url) { "https://opnsense.lan" }
  let(:client) { described_class.new(settings: { "url" => url }, credential: "key:secret") }
  let(:auth) { { "Authorization" => "Basic #{Base64.strict_encode64('key:secret')}" } }
  let(:refused) { described_class::Refused }

  def rows(*rows) = { status: 200, body: { rows:, rowCount: rows.size }.to_json }

  def row(identifier, name, device, cidr, lock: "1") = { "identifier" => identifier, "descr" => name, "if" => device, "ipaddr" => cidr, "lock" => lock }

  let(:legacy) { [ row("lan", "PROTECTED", "igb1", "10.27.0.1/24", lock: "0"), row("opt3", "CAMERA", "vlan0.70", "10.27.70.1/24", lock: "0") ] }
  let(:homealert) { row("opt9", "t_homealert", "vlan05", "10.29.192.1/28") }

  # GETs carry no Content-Type (OPNsense refuses a GET that claims JSON).
  def assignments(*extra)
    stub_request(:get, "#{url}/api/interfaces/assignment/search_item?current=1&rowCount=-1").with(headers: auth) { _1.headers["Content-Type"].nil? }.to_return(rows(*legacy, *extra))
  end

  def ok(path, answer = {}) = stub_request(:post, "#{url}/api/#{path}").with(headers: { "Content-Type" => "application/json" }).to_return(status: 200, body: answer.to_json)

  it "finds a tenant's VLAN device by parent and tag" do
    stub_request(:get, "#{url}/api/interfaces/vlan_settings/search_item?current=1&rowCount=-1")
      .to_return(rows({ "if" => "igb1", "tag" => "70", "vlanif" => "vlan0.70" }, { "if" => "igb3", "tag" => "2901", "vlanif" => "vlan05" }, { "if" => "igb2", "tag" => "2801" }))
    expect(client.vlan_device(parent: "igb3", tag: 2901)).to eq("vlan05")
    expect(client.vlan_device(parent: "igb1", tag: 2901)).to be_nil
    expect(client.vlan_device(parent: "igb2", tag: 2801)).to be_nil # no vlanif in the answer
  end

  it "assigns the interface with its gateway address, applies it, and returns the identifier OPNsense lists" do
    stub_request(:get, %r{/assignment/search_item}).to_return(rows(*legacy), rows(*legacy, homealert))
    add = ok("interfaces/assignment/add_item", result: "saved", uuid: "opt9")
      .with(body: { interface: { if: "vlan05", descr: "t_homealert", enable: "1", type4: "staticv4", ipaddr: "10.29.192.1/28" } }.to_json)
    apply = ok("interfaces/assignment/reconfigure", status: "ok")
    expect(client.assign!(device: "vlan05", name: "t_homealert", cidr: "10.29.192.1/28")).to eq("opt9")
    expect([ add, apply ]).to all(have_been_requested.once)
  end

  it "applies one already assigned as asked (a retry after a failed apply), and refuses one that differs or a device in use" do
    assignments(homealert, row("opt8", "t_fleet", "vlan04", "10.27.192.1/28"))
    apply = ok("interfaces/assignment/reconfigure")
    expect(client.assign!(device: "vlan05", name: "t_homealert", cidr: "10.29.192.1/28")).to eq("opt9")
    expect(apply).to have_been_requested.once
    expect { client.assign!(device: "vlan06", name: "t_homealert", cidr: "10.29.192.1/28") }.to raise_error(refused, /assigned already, to vlan05/)
    expect { client.assign!(device: "vlan04", name: "t_shadetree", cidr: "10.28.192.1/28") }.to raise_error(refused, /vlan04 is assigned already, as t_fleet/)
    expect(a_request(:post, /add_item/)).not_to have_been_made
  end

  it "refuses names, devices and addresses that aren't a tenant's before sending anything" do
    expect { client.assign!(device: "igb1", name: "t_x", cidr: "10.0.0.1/28") }.to raise_error(refused, /isn't a VLAN device/)
    expect { client.assign!(device: "vlan05", name: "PROTECTED", cidr: "10.0.0.1/28") }.to raise_error(refused, /isn't a tenant's interface name/)
    expect { client.assign!(device: "vlan05", name: "t_x", cidr: "10.0.0.1") }.to raise_error(refused, %r{isn't an address/prefix})
    expect { client.unassign!(name: "CAMERA") }.to raise_error(refused, /isn't a tenant's interface name/)
    expect { client.kea_stop!(name: "CAMERA") }.to raise_error(refused, /isn't a tenant's interface name/)
    expect(a_request(:any, /opnsense/)).not_to have_been_made
  end

  it "never changes a hand-made interface that someone described like a tenant's" do
    assignments(row("opt3", "t_cameras", "vlan0.70", "10.27.70.1/24"), row("lan", "t_platform", "igb1", "10.27.0.1/24"))
    expect { client.unassign!(name: "t_platform") }.to raise_error(refused, /lan \(t_platform, igb1\) isn't a tenant's interface/)
    expect { client.kea_stop!(name: "t_platform") }.to raise_error(refused, /isn't a tenant's interface/)
    expect(a_request(:post, /opnsense/)).not_to have_been_made
    assignments(homealert, row("opt7", "t_homealert", "vlan06", "10.29.192.1/28"))
    expect { client.unassign!(name: "t_homealert") }.to raise_error(refused, /2 interfaces are described t_homealert/)
  end

  it "says why OPNsense didn't save, and tells a refusal from an outage" do
    stub_request(:get, %r{/assignment/search_item}).to_return(rows(*legacy), rows(*legacy))
    ok("interfaces/assignment/add_item", result: "failed", validations: { "interface.if" => "A value is required." })
    expect { client.assign!(device: "vlan05", name: "t_x", cidr: "10.0.0.1/28") }.to raise_error(refused, /didn't save t_x: .*A value is required/)
    ok("interfaces/assignment/add_item", result: "saved", uuid: "opt9")
    ok("interfaces/assignment/reconfigure")
    expect { client.assign!(device: "vlan05", name: "t_x", cidr: "10.0.0.1/28") }.to raise_error(refused, /saved t_x but doesn't list it/)
    stub_request(:get, %r{/assignment/search_item}).to_return(status: 403)
    expect { client.assignments }.to raise_error(refused, /refused the key .* Interfaces: Assignments/)
    stub_request(:get, %r{/assignment/search_item}).to_return(status: 503)
    expect { client.assignments }.to raise_error(described_class::Unavailable, /HTTP 503/)
    stub_request(:get, %r{/assignment/search_item}).to_return(status: 404)
    expect { client.assignments }.to raise_error(refused, /HTTP 404/)
    stub_request(:get, %r{/assignment/search_item}).to_return(status: 200, body: "<html>")
    expect { client.assignments }.to raise_error(refused, /isn't JSON/)
    stub_request(:get, %r{/assignment/search_item}).to_return(status: 200, body: "[]")
    expect { client.assignments }.to raise_error(refused, /isn't an object/)
    stub_request(:get, %r{/assignment/search_item}).to_return(status: 200, body: "{}")
    expect { client.assignments }.to raise_error(refused, /had no rows/)
  end

  it "verifies a hand assignment and names what differs" do
    assignments(row("opt9", "t_homealert", "vlan05", "10.29.192.9/28"), row("x1", "t_odd", "vlan07", "10.29.192.17/28"))
    expect(client.verify(device: "vlan05", name: "t_homealert", cidr: "10.29.192.1/28")).to eq([ false, "its address is 10.29.192.9/28, not 10.29.192.1/28" ])
    expect(client.verify(device: "vlan05", name: "t_other", cidr: "10.29.192.1/28")).to eq([ false, "no interface is described t_other" ])
    expect(client.verify(device: "vlan05", name: "t_homealert", cidr: "10.29.192.9/28")).to eq([ true, "opt9" ])
    expect(client.verify(device: "vlan07", name: "t_odd", cidr: "10.29.192.17/28")).to eq([ false, "its identifier is x1, not optN" ])
  end

  it "unassigns: unlocks if locked, deletes by identifier and applies; for one that's gone, applies again" do
    assignments(homealert)
    unlock = ok("interfaces/assignment/set_item/opt9", result: "saved").with(body: { interface: { lock: "0" } }.to_json)
    delete = ok("interfaces/assignment/del_item/opt9", result: "deleted")
    apply = ok("interfaces/assignment/reconfigure")
    expect(client.unassign!(name: "t_homealert")).to be(true)
    expect([ unlock, delete ]).to all(have_been_requested.once)
    expect(client.unassign!(name: "t_gone")).to be(false)
    expect(apply).to have_been_requested.twice

    assignments(homealert.merge("lock" => "0"))
    expect(client.unassign!(name: "t_homealert")).to be(true)
    expect(unlock).to have_been_requested.once # not again: it wasn't locked
    ok("interfaces/assignment/del_item/opt9", result: "failed", message: "Interface locked, unset lock first before removal")
    expect { client.unassign!(name: "t_homealert") }.to raise_error(refused, /didn't remove t_homealert: Interface locked/)
    assignments(homealert)
    ok("interfaces/assignment/set_item/opt9", result: "failed")
    expect { client.unassign!(name: "t_homealert") }.to raise_error(refused, /didn't unlock t_homealert: failed/)
  end

  it "adds and removes only the tenant's interface in Kea's list, keeping the hand-made ones, and applies on a retry" do
    assignments(homealert)
    kea = ->(selected) { { status: 200, body: { dhcpv4: { general: { interfaces: %w[lan opt1 opt3 opt9].to_h { [ _1, { value: _1, selected: selected.include?(_1) ? 1 : 0 } ] } } } }.to_json } }
    stub_request(:get, "#{url}/api/kea/dhcpv4/get").to_return(kea.(%w[lan opt3]), kea.(%w[lan opt3 opt9]), kea.(%w[lan opt3 opt9]))
    set = ok("kea/dhcpv4/set", result: "saved")
    apply = ok("kea/service/reconfigure")
    expect(client.kea_serve!(name: "t_homealert")).to be(true)
    expect(a_request(:post, "#{url}/api/kea/dhcpv4/set").with(body: { dhcpv4: { general: { interfaces: "lan,opt3,opt9" } } }.to_json)).to have_been_made
    expect(client.kea_serve!(name: "t_homealert")).to be(false) # already listed: applied again, not set
    expect(client.kea_stop!(name: "t_homealert")).to be(true)
    expect(a_request(:post, "#{url}/api/kea/dhcpv4/set").with(body: { dhcpv4: { general: { interfaces: "lan,opt3" } } }.to_json)).to have_been_made
    expect(set).to have_been_requested.twice
    expect(apply).to have_been_requested.times(3)
    expect { client.kea_serve!(name: "t_gone") }.to raise_error(refused, /no interface is described t_gone/)
    ok("kea/dhcpv4/set", result: "failed")
    stub_request(:get, "#{url}/api/kea/dhcpv4/get").to_return(kea.(%w[lan opt3 opt9]))
    expect { client.kea_stop!(name: "t_homealert") }.to raise_error(refused, /didn't save Kea's interfaces/)
    stub_request(:get, "#{url}/api/kea/dhcpv4/get").to_return(status: 200, body: "{}")
    expect { client.kea_serve!(name: "t_homealert") }.to raise_error(refused, /no general section/)
  end

  it "checks a hand-made assignment through the interfaces overview, and says when the key can't read it either" do
    overview = stub_request(:get, "#{url}/api/interfaces/overview/interfaces_info?current=1&rowCount=-1")
    overview.to_return(rows({ "identifier" => "opt9", "description" => "t_fleet", "ipv4" => [ { "ipaddr" => "10.27.192.1", "subnetbits" => 28 }, "junk" ] }))
    expect(client.check_overview(identifier: "opt9", name: "t_fleet", cidr: "10.27.192.1/28")).to eq([ true, nil ])
    expect(client.check_overview(identifier: "opt9", name: "t_shadetree", cidr: "10.28.192.1/28"))
      .to eq([ false, "opt9 is described t_fleet, not t_shadetree and opt9's address is 10.27.192.1/28, not 10.28.192.1/28" ])
    overview.to_return(rows({ "identifier" => "opt9" }))
    expect(client.check_overview(identifier: "opt9", name: "t_fleet", cidr: "10.27.192.1/28")).to eq([ false, "opt9 is described nothing, not t_fleet and opt9's address is unset, not 10.27.192.1/28" ])
    expect { client.check_overview(identifier: "lan", name: "t_fleet", cidr: "10.27.192.1/28") }.to raise_error(refused, /isn't an optN identifier/)
    overview.to_return(status: 403, body: "{}")
    expect { client.check_overview(identifier: "opt9", name: "t_fleet", cidr: "10.27.192.1/28") }.to raise_error(described_class::Forbidden, /HTTP 403/)
    stub_request(:get, %r{/assignment/search_item}).to_return(status: 404)
    expect { client.assignments }.to raise_error(described_class::Forbidden, "OPNsense has no /api/interfaces/assignment/search_item (HTTP 404): it's older than 26.7, or the API moved")
  end
end

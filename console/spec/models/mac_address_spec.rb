require "rails_helper"

# Console-assigned static MAC addresses (VOLUME-REBUILD; owner, 2026-12-21): in ESXi's static range, each given out
# once across every root and tenant, never reused.
RSpec.describe MacAddress do
  it "gives out the next address in ESXi's static range, once, recording whose it is" do
    expect(described_class.allocate!(tenant: "web", name: "app-1")).to eq("00:50:56:00:00:01")
    expect(described_class.allocate!(tenant: "legacy/fleet", name: "db-1")).to eq("00:50:56:00:00:02")
    expect(described_class.order(:number).pluck(:number, :tenant, :instance_name)).to eq([ [ 1, "web", "app-1" ], [ 2, "legacy/fleet", "db-1" ] ])
    # Never reused: a retired instance's, or one whose change was closed, stays given out.
    described_class.where(number: 2).update_all(tenant: "gone")
    expect(described_class.allocate!(tenant: "web", name: "app-1")).to eq("00:50:56:00:00:03")
  end

  it "skips an address any instance's state or file holds, current or retired" do
    Instance.create!(tenant: "legacy/fleet", name: "a", address: "module.a", mac_address: "00:50:56:00:00:01", removed_at: 1.day.ago)
    Instance.create!(tenant: "legacy/fleet", name: "b", address: "module.b", file_values: { "mac_address" => "00:50:56:00:00:02" })
    Instance.create!(tenant: "legacy/fleet", name: "c", address: "module.c", mac_address: "00:0c:29:aa:bb:cc")
    expect(described_class.allocate!(tenant: "web", name: "d")).to eq("00:50:56:00:00:03")
  end

  it "writes the address from its last 22 bits, and refuses once the range is given out" do
    expect([ 0, 0x0A_0B0C, described_class::LAST ].map { described_class.address_for(_1) }).to eq([ "00:50:56:00:00:00", "00:50:56:0a:0b:0c", "00:50:56:3f:ff:ff" ])
    described_class.create!(number: described_class::LAST, address: "00:50:56:3f:ff:ff", tenant: "web", instance_name: "z")
    expect { described_class.allocate!(tenant: "web", name: "y") }.to raise_error(described_class::Exhausted, "every static MAC address from 00:50:56:00:00:00 to 00:50:56:3f:ff:ff is given out")
    expect(described_class.new(number: 1, address: "00:0c:29:aa:bb:cc", tenant: "web", instance_name: "x")).not_to be_valid
  end
end

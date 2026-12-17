require "rails_helper"

# Which reported addresses can be a VM's own (VM-GUEST-ADDRESS), as modules/vm chooses its record's.
RSpec.describe GuestAddress do
  it "takes the VM's own IPv4 addresses, on every homelab network" do
    expect(%w[10.27.0.12 10.27.192.3 10.28.0.56 10.29.0.4 192.168.1.10 172.15.255.1 172.32.0.1]).to all(satisfy { described_class.own?(_1) })
  end

  it "never takes a Docker bridge's (172.16.0.0/12), link-local, loopback, IPv6 or anything not an address" do
    expect([ "172.16.0.1", "172.17.0.1", "172.18.0.1", "172.30.5.1", "172.31.255.254", "169.254.1.1", "127.0.0.1",
             "fe80::1", "fd00::1", "999.1.1.1", "", nil ]).to all(satisfy { !described_class.own?(_1) })
  end

  it "picks the first that can be the VM's own, in the order given" do
    expect(described_class.pick("172.18.0.1", [ "172.18.0.1", "fe80::1", "10.28.0.56", "10.28.0.57" ])).to eq("10.28.0.56")
    expect(described_class.pick("10.28.0.57", [ "10.28.0.56" ])).to eq("10.28.0.57")
    expect(described_class.pick("", nil)).to be_nil
  end
end

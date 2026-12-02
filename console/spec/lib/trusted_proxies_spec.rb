require "rails_helper"
require Rails.root.join("lib/trusted_proxies").to_s

# R62-1: the visitor's address through cloudflared on lb, then kamal-proxy on the kamal network.
RSpec.describe TrustedProxies do
  # The header chain kamal-proxy delivers: the visitor as cloudflared saw them, then lb as kamal-proxy saw it.
  def remote_ip(trusted, forwarded_for: "203.0.113.7, 192.168.1.10", remote_addr: "172.30.9.2")
    env = Rack::MockRequest.env_for("/", "REMOTE_ADDR" => remote_addr, "HTTP_X_FORWARDED_FOR" => forwarded_for)
    ActionDispatch::RemoteIp.new(->(_) { [ 200, {}, [] ] }, true, trusted).call(env)
    env["action_dispatch.remote_ip"].to_s
  end

  it "parses addresses and CIDRs, ignoring blanks and spaces" do
    expect(described_class.parse(" 172.30.9.0/24, 192.168.1.10 ,")).to eq([ IPAddr.new("172.30.9.0/24"), IPAddr.new("192.168.1.10") ])
    expect(described_class.parse("")).to be_nil
    expect(described_class.parse(nil)).to be_nil
  end

  it "refuses an entry that is not an address, so a typo stops the boot" do
    expect { described_class.parse("172.30.9.0/24, lb.lan") }.to raise_error(ArgumentError, /"lb.lan" is not an IP address/)
  end

  it "finds the visitor when both hops are trusted" do
    expect(remote_ip(described_class.parse("172.30.9.0/24, 192.168.1.10"))).to eq("203.0.113.7")
  end

  it "would make every visitor lb with only the kamal subnet trusted, which is why lb is listed" do
    expect(remote_ip(described_class.parse("172.30.9.0/24"))).to eq("192.168.1.10")
  end

  it "does not let another LAN host that reaches kamal-proxy directly name an address" do
    expect(remote_ip(described_class.parse("172.30.9.0/24, 192.168.1.10"), forwarded_for: "203.0.113.7, 192.168.1.66")).to eq("192.168.1.66")
  end
end

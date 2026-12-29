require "rails_helper"

# Ending what is connected through a rule that was taken away (RAILS-CREATE, ADR 0026 section 5).
RSpec.describe Integrations::OpnsenseStates do
  let(:states) { described_class.new(settings: { "url" => "https://opnsense.lan" }, credential: "key:secret") }
  let(:list) { "https://opnsense.lan/api/diagnostics/firewall/query_states" }

  def state(id, src: "10.28.192.34", dst: "10.27.192.34", port: "443", proto: "tcp", **rest) = { "id" => id, "src_addr" => src, "dst_addr" => dst, "dst_port" => port, "proto" => proto, "nat_addr" => nil, **rest.stringify_keys }

  def ended = WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map { _1.uri.path }.grep(/del_state/).map { _1.split("del_state/").last }

  it "ends the states from that network to those ports of the address, one by one, and no other" do
    asked = stub_request(:post, list).with(body: { current: 1, rowCount: 9999, searchPhrase: "10.28.192.32/28 10.27.192.34" }.to_json)
                                     .to_return(status: 200, body: { rows: [ state("a1/b1"), state("a2/b1", port: "8443"), state("a3/b1", src: "10.28.192.50"), state("a4/b1", dst: "10.27.192.35"), state("a5/b1", proto: "udp"),
                                                                             state("a6/b1", port: "8001"), state("a7/b1", src: "nonsense"), state("../x"), state("a1/b1") ] }.to_json)
    stub_request(:post, %r{/del_state/}).to_return(status: 200, body: { result: "ok" }.to_json)
    expect(states.end_between!(from: "10.28.192.32/28", address: "10.27.192.34", ports: [ "443", "8000:8010" ], protocol: "TCP")).to eq(2)
    expect(asked).to have_been_requested.once
    expect(ended).to contain_exactly("a1/b1", "a6/b1")
  end

  it "ends a forward's from anywhere, by the address it leads to" do
    stub_request(:post, list).with(body: hash_including("searchPhrase" => "10.28.192.34")).to_return(status: 200, body: { rows: [ state("a1/b1", src: "203.0.113.9", dst: "198.51.100.1", port: "8443", nat_addr: "10.28.192.34", nat_port: "443"), state("a2/b1", src: "203.0.113.9", dst: "198.51.100.1", nat_addr: "10.28.192.34", nat_port: "80") ] }.to_json)
    stub_request(:post, %r{/del_state/a1/b1}).to_return(status: 200, body: "{}")
    expect(states.end_between!(address: "10.28.192.34", ports: [ "443" ], protocol: "TCP/UDP")).to eq(1)
  end

  it "leaves what another rule still lets in" do
    stub_request(:post, list).to_return(status: 200, body: { rows: [ state("a1/b1", src: "203.0.113.9"), state("a2/b1", src: "10.28.192.40"), state("a3/b1", src: "10.27.0.9"), state("a4/b1", src: "10.27.0.9", port: "22"), state("a5/b1", src: "10.28.192.40", port: "22"), state("a6/b1", src: "10.28.192.40", proto: "udp") ] }.to_json)
    stub_request(:post, %r{/del_state/}).to_return(status: 200, body: "{}")
    expect(states.end_between!(address: "10.27.192.34", ports: [ "22", "443" ], protocol: "TCP/UDP",
                                except: [ { "net" => "10.28.192.32/28", "ports" => [ "400:500" ], "protocol" => "TCP" }, { "net" => "10.27.0.0/24", "ports" => [ "22" ], "protocol" => "TCP" } ])).to eq(4)
    expect(ended).to contain_exactly("a1/b1", "a3/b1", "a5/b1", "a6/b1") # each network is spared only on its own ports
  end

  it "may when the key can list them, and not when it is refused or nothing answers" do
    stub_request(:post, list).to_return({ status: 200, body: { rows: [] }.to_json }, { status: 403, body: "" }, { status: 200, body: "x" }, { status: 200, body: "[]" }, { status: 200, body: "{}" })
    expect(Array.new(5) { states.allowed? }).to eq([ true, false, false, false, false ])
    stub_request(:post, list).to_timeout
    expect(states.allowed?).to be(false)
  end
end

require "rails_helper"

# The worker's fleet-cmdb client (ADR 0015), against fleet-cmdb's operator API contract (its docs/api/operator), stubbed.
RSpec.describe Integrations::FleetCmdb do
  before { stub_fleet_cmdb_dashboard }
  let(:credential) { "svc_#{'a' * 20}.#{'s' * 43}" }
  let(:api) { "https://fleet.example.lan/api/operator/v1" }
  let(:waits) { [] }
  let(:client) { described_class.new(settings: { "url" => "https://fleet.example.lan" }, credential:, wait: ->(seconds) { waits << seconds }) }
  let(:token) { "T" * 43 }
  let(:host) { { id: 412, name: "stg-fleet", hostname: "stg-fleet", enrollment_state: "pending", liveness: nil, agent_version: nil, first_seen_at: nil, last_seen_at: nil, tags: [], managed: true } }

  def json(body, status: 200, headers: {}) = { status:, body: body.to_json, headers: { "Content-Type" => "application/json" }.merge(headers) }

  def error(code, status:, headers: {}, **extra) = json({ error: { code:, message: "words", request_id: "r1", **extra } }, status:, headers:)

  it "pre-registers a host with its credential and returns the token once, with its expiry" do
    stub = stub_request(:post, "#{api}/hosts").with(body: { name: "stg-fleet", hostname: "stg-fleet", description: "d" }.to_json,
                                                     headers: { "Authorization" => "Bearer #{credential}", "Content-Type" => "application/json" })
                                               .to_return(json({ host:, enrollment_token: { token:, expires_at: "2026-12-06T12:00:00Z" } }, status: 201))
    issued = client.preregister(name: "stg-fleet", hostname: "stg-fleet", description: "d")
    expect(issued).to have_attributes(token:, expires_at: Time.utc(2026, 12, 6, 12))
    expect(issued.host).to have_attributes(id: 412, hostname: "stg-fleet", enrollment_state: "pending", managed: true)
    expect(stub).to have_been_made.once
  end

  it "turns fleet-cmdb's errors into Refused with its code, the existing host's id and Retry-After" do
    stub_request(:post, "#{api}/hosts").to_return(error("host_exists", status: 409, host_id: 377))
    expect { client.preregister(name: "a", hostname: "a", description: "d") }.to raise_error(described_class::Refused) { |e|
      expect(e).to have_attributes(status: 409, code: "host_exists", host_id: 377, message: "fleet-cmdb answered HTTP 409 (host_exists)")
    }
    stub_request(:post, "#{api}/hosts/377/enrollment_token").with(body: "{}").to_return(status: 502, body: "<html>bad gateway</html>")
    expect { client.enrollment_token(377) }.to raise_error(described_class::Refused) { |e| expect(e).to have_attributes(status: 502, code: nil, message: "fleet-cmdb answered HTTP 502") }
    stub_request(:post, "#{api}/hosts/377/enrollment_token").to_return(json({ error: "not an object" }, status: 500))
    expect { client.enrollment_token(377) }.to raise_error(described_class::Refused) { expect(_1.code).to be_nil }
  end

  it "tries once more after a short Retry-After, and gives up with it after a long one or a second refusal" do
    stub_request(:post, "#{api}/hosts").to_return(error("overloaded", status: 503, headers: { "Retry-After" => "5" }),
                                                  json({ host:, enrollment_token: { token:, expires_at: "2026-12-06T12:00:00Z" } }, status: 201))
    expect(client.preregister(name: "a", hostname: "a", description: "d").token).to eq(token)
    expect(waits).to eq([ 5 ])
    stub_request(:get, "#{api}/hosts?hostname=a").to_return(error("rate_limited", status: 429, headers: { "Retry-After" => "5" }))
    expect { client.hosts("a") }.to raise_error(described_class::Refused) { expect(_1).to have_attributes(code: "rate_limited", retry_after: 5) }
    expect(waits).to eq([ 5, 5 ])
    stub_request(:get, "#{api}/hosts?hostname=a").to_return(error("rate_limited", status: 429, headers: { "Retry-After" => "60" }))
    expect { client.hosts("a") }.to raise_error(described_class::Refused) { expect(_1.retry_after).to eq(60) }
    expect(waits).to eq([ 5, 5 ])
  end

  it "keeps the worker alive across the wait before its one retry" do
    beats = 0
    beating = described_class.new(settings: { "url" => "https://fleet.example.lan" }, credential:, beat: -> { beats += 1 }, wait: ->(_) { })
    stub_request(:get, "#{api}/hosts?hostname=a").to_return(error("rate_limited", status: 429, headers: { "Retry-After" => "5" }), json({ hosts: [] }))
    expect(beating.hosts("a")).to eq([])
    expect(beats).to eq(3) # before each request, and once after the wait
  end

  it "accepts only the pinned certificate when the integration has a pin" do
    pin = ([ "AB" ] * 32).join(":")
    expect(Integrations::Http).to receive(:new).with(pin:, pinnable: true, beat: anything).and_call_original
    described_class.new(settings: { "url" => "https://fleet.example.lan", "certificate_sha256" => pin }, credential:)
  end

  it "never sends the credential to fleet-cmdb's public dashboard name, whatever was saved (review R107-S4)" do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:fleet_cmdb_dashboard_url).and_return("https://fleet.example.com")
    expect { described_class.new(settings: { "url" => "https://FLEET.example.com" }, credential:) }
      .to raise_error(Runs::Failure, "fleet-cmdb's API address is its public dashboard name: save its private agent hostname in Settings, Integrations")
    expect { described_class.new(settings: { "url" => "https://fleet.example.lan" }, credential:) }.not_to raise_error
  end

  it "tolerates a trailing dot on either name, and refuses to write at all until the dashboard is known (review R107-N3)" do
    stub_fleet_cmdb_dashboard("https://fleet.example.com.")
    expect { described_class.new(settings: { "url" => "https://fleet.example.com" }, credential:) }.to raise_error(Runs::Failure, /public dashboard name/)
    stub_fleet_cmdb_dashboard(nil)
    expect { described_class.new(settings: { "url" => "https://fleet.example.lan" }, credential:) }.to raise_error(Runs::Failure, described_class::UNGUARDED)
    expect(described_class.ready?).to be(false)
  end

  it "reads hosts by hostname and retires one with its hostname" do
    stub_request(:get, "#{api}/hosts?hostname=sandbox").to_return(json({ hosts: [ host.merge(id: 245, hostname: "sandbox", managed: false) ], next_after: nil }))
    expect(client.hosts("sandbox").sole).to have_attributes(id: 245, managed: false)
    stub_request(:post, "#{api}/hosts/245/retire").with(body: { hostname: "sandbox" }.to_json).to_return(json({ host: host.merge(id: 245, enrollment_state: "retired") }))
    expect(client.retire(245, hostname: "sandbox")).to have_attributes(id: 245, enrollment_state: "retired")
  end

  it "refuses answers that aren't what the contract says, without showing them" do
    stub_request(:post, "#{api}/hosts/1/enrollment_token").to_return(json({ host:, enrollment_token: { token: "short", expires_at: "x" } }, status: 201))
    expect { client.enrollment_token(1) }.to raise_error(Integrations::Http::Unreachable, "fleet-cmdb's answer had no enrollment token")
    stub_request(:post, "#{api}/hosts/1/enrollment_token").to_return(json({ host:, enrollment_token: { token:, expires_at: "not a time" } }, status: 201))
    expect { client.enrollment_token(1) }.to raise_error(Integrations::Http::Unreachable, "fleet-cmdb's answer wasn't a host with a token")
    stub_request(:get, "#{api}/hosts?hostname=a").to_return(json({ hosts: [ { id: "x" } ] }))
    expect { client.hosts("a") }.to raise_error(Integrations::Http::Unreachable, "fleet-cmdb's answer wasn't a host")
  end
end

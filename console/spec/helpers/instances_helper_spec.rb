require "rails_helper"

# Links into fleet-cmdb's dashboard (P1-AGENTS): only from a plain https origin.
RSpec.describe InstancesHelper do
  around do |example|
    saved = Rails.configuration.x.console[:fleet_cmdb_dashboard_url]
    example.run
  ensure
    Rails.configuration.x.console[:fleet_cmdb_dashboard_url] = saved
  end

  def with_dashboard(url)
    Rails.configuration.x.console[:fleet_cmdb_dashboard_url] = url
    helper.fleet_cmdb_url("/agents/install")
  end

  it "builds links only from an https origin with no path or query" do
    expect(with_dashboard("https://fleet.example.net")).to eq("https://fleet.example.net/agents/install")
    expect(with_dashboard("https://fleet.example.net:8443/")).to eq("https://fleet.example.net:8443/agents/install")
    [ nil, "", "http://fleet.example.net", "javascript:alert(1)", "https://fleet.example.net/app", "https://fleet.example.net?x=1", "https:///x", "https://bad host", "https://fleet.example.net#f", "https://user:pass@fleet.example.net" ].each do |url|
      expect(with_dashboard(url)).to be_nil, url.inspect
    end
  end

  it "finds a host by its hostname, escaped" do
    Rails.configuration.x.console[:fleet_cmdb_dashboard_url] = "https://fleet.example.net"
    expect(helper.fleet_cmdb_host_url(Instance.new(name: "a b&c"))).to eq("https://fleet.example.net/?q=a+b%26c")
  end

  it "reads the fleet agent's liveness as the worker last stored it from fleet-cmdb, nil before any read (FLEET-AGENT-SERVICE)" do
    expect(helper.instance_fleet_liveness(Instance.new(name: "fleet"))).to be_nil
    %w[online stale offline pending].each do |liveness|
      expect(helper.instance_fleet_liveness(Instance.new(name: "fleet", fleet_host_id: 7, fleet_liveness: liveness, fleet_read_at: Time.current))).to eq(liveness)
    end
  end

  it "says the agent is installed when the services row lists it" do
    expect(helper.fleet_agent_listed?(nil)).to be(false)
    expect(helper.fleet_agent_listed?(InstanceService.new(services: { "docker" => {} }))).to be(false)
    expect(helper.fleet_agent_listed?(InstanceService.new(services: { "fleet_agent" => {} }))).to be(true)
  end
end

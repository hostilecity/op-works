require "rails_helper"

# Links into Fleet Security's dashboard (P1-AGENTS): only from a plain https origin.
RSpec.describe InstancesHelper do
  # The integration's public dashboard address (owner, 2026-12-17), read once per page: a new helper for each.
  def with_dashboard(url)
    Integration.for("fleet_cmdb").update!(settings: { "dashboard_url" => url })
    helper.remove_instance_variable(:@fleet_cmdb_dashboard) if helper.instance_variable_defined?(:@fleet_cmdb_dashboard)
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
    fleet_cmdb_dashboard!("https://fleet.example.net")
    expect(helper.fleet_cmdb_host_url(Instance.new(name: "a b&c"))).to eq("https://fleet.example.net/?q=a+b%26c")
  end

  it "reads the fleet agent's liveness as the worker last stored it from Fleet Security, nil before any read (FLEET-AGENT-SERVICE)" do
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

  # The Disk signal watches / and the instance's volumes at /srv/<name> (VOLUME-DISKS): the worst speaks for it.
  it "shows the worst of / and the volumes' filesystems: the first to fill, else the fullest" do
    series = lambda do |subject, *bytes|
      samples = bytes.each_with_index.map { |used, i| SizeSample.new(kind: "filesystem", subject:, bytes: used, capacity: 100_000, taken_at: Time.current - ((bytes.size - 1 - i) * 30).days) }
      SizeSample::Series.new(kind: "filesystem", subject:, samples:)
    end
    flat = [ series.("/", 50_000, 50_000), series.("/srv/data", 85_000, 85_000), series.("/srv/other", 99_000, 99_000) ]
    expect(helper.send(:disk_signal, flat)).to have_attributes(subject: "/", value: "50% used", level: :ok)
    expect(helper.send(:disk_signal, flat, %w[/srv/data])).to have_attributes(subject: "/srv/data", value: "85% used", level: :warn)
    filling = [ series.("/", 40_000, 75_000), *flat.drop(1) ] # well inside the alert's 30 days, not on its edge
    expect(helper.send(:disk_signal, filling, %w[/srv/data])).to have_attributes(subject: "/", level: :fail)
    # A full / that isn't growing outranks a volume growing slowly (filling beyond the alert's 30 days).
    mixed = [ series.("/", 95_000, 95_000), series.("/srv/data", 10_000, 11_000) ]
    expect(helper.send(:disk_signal, mixed, %w[/srv/data])).to have_attributes(subject: "/", value: "95% used", level: :warn)
    # Of two filling soon, the first to fill; of two at the same level not filling, the fullest.
    soon = [ series.("/", 10_000, 60_000), series.("/srv/data", 80_000, 95_000) ]
    expect(helper.send(:disk_signal, soon, %w[/srv/data])).to have_attributes(subject: "/srv/data", level: :fail)
    quiet = [ series.("/", 81_000, 81_000), series.("/srv/data", 90_000, 90_000) ]
    expect(helper.send(:disk_signal, quiet, %w[/srv/data])).to have_attributes(subject: "/srv/data", level: :warn)
    # A current filesystem before a stale one at the same level.
    stale = SizeSample::Series.new(kind: "filesystem", subject: "/srv/data", samples: [ SizeSample.new(kind: "filesystem", subject: "/srv/data", bytes: 99_000, capacity: 100_000, taken_at: 5.days.ago) ])
    expect(helper.send(:disk_signal, [ stale, series.("/", 81_000, 81_000) ], %w[/srv/data])).to have_attributes(subject: "/", level: :warn)
  end
end

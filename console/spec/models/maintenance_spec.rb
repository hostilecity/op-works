require "rails_helper"

# The console's copy of who is in maintenance, and what it says beside each tunnel's own record (INSTANCE-MAINTENANCE, FR-6.8;
# ADR 0001's exception): the rows of the spec's "meanwhile" table that the console has a part in. The role's part, which
# keeps the names whatever it is given, is ansible/tests/test_tunnel_maintenance.py's.
RSpec.describe Maintenance do
  include_context "a tunnel with maintenance"

  let(:operator) { create(:operator) }

  before do
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }
    routes!(tunnel, "app.example.net" => "web-1", "shop.example.net" => "db-1")
  end

  def read!(on, names, **holds)
    found!(on, names, **holds)
    described_class.read!(on, TunnelRead.for(on).vm["maintenance"])
  end

  def ended = AuditEvent.where(action: "maintenance.ended").order(:id).map { [ _1.actor_label, _1.target_label, _1.changeset ] }

  describe "what counts as on or off" do
    it "is on only when the tunnel's instance showed all of it" do
      on!
      expect(status.state).to eq(:on)
      { { loaded: false } => :unknown, { matches: false } => :unknown, { file: "unreadable" } => :unknown, { ready: false } => :tunnel_down, { page: false } => :silent, { file: nil } => :unknown }.each do |holds, state|
        found!(tunnel, [ "web-1" ], **holds)
        expect(status.state).to eq(state), holds.to_s
        expect(status.hostnames).to eq([])
      end
    end

    it "says nothing for an instance with no route, or one never switched" do
      expect([ status("cache-1").state, status("cache-1").routed?, status("cache-1").turn_off? ]).to eq([ nil, false, false ])
      expect([ status.state, status.routed?, status.turn_off? ]).to eq([ nil, true, false ])
      found!(tunnel, [])
      expect(status.state).to be_nil
    end

    it "still says it is on once the last route is gone, and can be turned off" do
      on!
      routes!(tunnel, "shop.example.net" => "db-1")
      expect(status).to have_attributes(state: :on, hostnames: [], turn_off?: true, routed?: false)
      expect(MaintenanceRequest.new(name: "web-1", turn: "on").stop.message).to eq("No tunnel of the console's sends a hostname to web-1.")
      expect(MaintenanceRequest.new(name: "web-1", turn: "off").submit!(actor: operator).size).to eq(1)
    end

    it "goes by the last of a switch and a read, whichever that is" do
      on!
      switch!("off", state: "succeeded", outcome: "switched", at: 1.minute.from_now)
      copy = described_class.sole
      copy.update!(on: false, tunnels: [])
      expect(status.state).not_to eq(:on)
      found!(tunnel, [ "web-1" ], at: 2.minutes.from_now) # turned on again by hand
      expect(status.state).to eq(:differ)
      expect(status.there?).to be(true)
    end
  end

  describe "the console and a tunnel differ" do
    it "asks which is right, and changes neither, after its database was restored from before maintenance" do
      read!(tunnel, [ "web-1" ])
      expect(status).to have_attributes(state: :differ, there?: true, turn_off?: true)
      expect(described_class.count).to eq(0)
      expect(described_class.playbook_vars).to eq("cloudflare_tunnel_maintenance" => [], "cloudflare_tunnel_renamed" => {})
      expect(switches).to be_empty
    end

    it "asks too after it was restored from while it was on" do
      copy!(web, tunnel)
      read!(tunnel, [])
      expect(status).to have_attributes(state: :differ, there?: false)
      expect(described_class.sole.on).to be(true) # nothing is corrected by itself
      expect(switches).to be_empty
    end
  end

  describe "a first route on another tunnel" do
    let!(:second) { instance!("tunnel-2", tenant: "edge") }

    it "is given the names that are on or being turned on, and the copy gains that tunnel once a read found it there" do
      on!
      expect(described_class.names).to eq([ "web-1" ])
      routes!(second, "www2.example.net" => "web-1")
      read!(second, [ "web-1" ], ready: false)
      expect(described_class.sole.tunnels).to eq([ tunnel.id ])
      read!(second, [ "web-1" ])
      expect(described_class.sole.tunnels).to eq([ tunnel.id, second.id ])
      expect(status).to have_attributes(state: :on, hostnames: %w[app.example.net www2.example.net])
    end

    it "is said to show the app while that tunnel hasn't got it" do
      on!
      routes!(second, "www2.example.net" => "web-1")
      read!(second, [])
      expect(status.state).to eq(:partly)
      expect(status.left_out.map(&:name)).to eq([ "tunnel-2" ])
    end
  end

  describe "the tunnel goes" do
    it "ends it there alone, with an audit line, and altogether with its last tunnel" do
      second = instance!("tunnel-2", tenant: "edge")
      routes!(second, "www2.example.net" => "web-1")
      on!(web, tunnel, second)
      described_class.transaction { described_class.tunnel_gone!(tunnel) }
      expect(described_class.sole).to have_attributes(on: true, tunnels: [ second.id ], changed_by_label: "jane@example.com")
      described_class.transaction { described_class.tunnel_gone!(second) }
      expect(described_class.sole).to have_attributes(on: false, tunnels: [], changed_by_label: nil, changed_at: nil)
      expect(ended).to eq([ "tunnel-1", "tunnel-2" ].map { [ "system", "web-1 in app", { "tunnel" => _1, "why" => "the tunnel was removed" } ] })
      InstanceService.where(name: %w[tunnel-1 tunnel-2]).delete_all
      expect(status.state).to be_nil
    end
  end

  describe "a new instance with the name of a retired one" do
    it "is turned off on every tunnel that shows the page for it, and says why" do
      on!
      web.update!(removed_at: 1.day.ago)
      expect(status.state).to eq(:on) # the page stays while a route names it
      runs = described_class.end_for_new!("web-1")
      expect(runs.sole).to have_attributes(parameters: { "tenant" => "edge", "instance" => "tunnel-1", "app" => "web-1", "turn" => "off" }, started_by_type: "system")
      expect(ended).to eq([ [ "system", "web-1 in app", { "why" => "a new instance has the name web-1" } ] ])
    end

    it "does the same for a name only a tunnel still has, and nothing for any other" do
      found!(tunnel, [ "old-1" ])
      expect(described_class.end_for_new!("old-1").sole.parameters).to include("app" => "old-1", "turn" => "off")
      expect(ended.sole.second).to eq("old-1")
      expect(described_class.end_for_new!("web-1")).to eq([])
      expect(ended.size).to eq(1)
    end

    it "ends the copy alone when no tunnel is left to ask" do
      copy!(web, tunnel)
      InstanceService.delete_all
      expect(described_class.end_for_new!("web-1")).to eq([])
      expect(described_class.sole).to have_attributes(on: false, tunnels: [], changed_by_label: "system")
      expect(ended.size).to eq(1)
    end
  end

  it "settles a switch of a name the console never knew, with the name alone in the audit log" do
    switch!("on", app: "old-1", reason: "interrupted")
    read!(tunnel, [ "old-1" ])
    expect(AuditEvent.where(action: "maintenance.turned_on").sole.target_label).to eq("old-1")
    expect(described_class.count).to eq(0)
  end

  it "doesn't settle a turn off as done while the name is there, or before the read is certain" do
    on!
    run = switch!("off", reason: "interrupted", at: 1.minute.from_now)
    travel 2.minutes
    read!(tunnel, [], loaded: false)
    expect(MaintenanceSwitch.new(run.reload)).to be_unknown
    read!(tunnel, [ "web-1" ])
    expect(MaintenanceSwitch.new(run.reload).outcome).to eq("put_back")
    expect(described_class.sole.on).to be(true)
  end

  it "gives a page that visitors see and a page the console shows that are one and the same" do
    role = Rails.root.join("../ansible/roles/cloudflare_tunnel/files/maintenance.html").read
    expect(Rails.root.join("public/maintenance-page.html").read).to eq(role)
    expect(Rails.root.join("../docs/mockups/console/maintenance-page.html").read).to eq(role) # as the owner approved it
    expect(role).not_to match(/<script|<img|<link|https?:|url\(/i)
  end
end

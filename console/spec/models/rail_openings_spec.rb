require "rails_helper"

# What a tenant's rails open to each other, and exposing a port where that opens something (RAILS-CREATE, ADR 0026 sections 4 and
# 5).
RSpec.describe RailOpenings do
  let(:operator) { create(:operator) }
  let(:shop) { railed_tenant!("shop", "public", "protected", "private") }
  let(:web) { on_rail!(shop, "web-1", "protected") }
  let(:db) { on_rail!(shop, "db-1", "private") }

  def expose(instance, name, ports, operation: "expose") = (form = ExposeRequest.new(instance:, operation:, params: { "name" => name, "ports" => ports, "protocol" => "TCP" })).submit!(actor: operator).then { [ _1, form ] }

  def file(change) = change.file_operations.sole.last

  def apply(change)
    change.update!(state: "applied", merge_sha: "e" * 40, merged_at: Time.current)
    ExposeRequest.exposure_applied!(change)
  end

  it "goes one way, to the rail right behind" do
    rails = shop.all_rails.index_by(&:posture)
    fronts = rails.transform_values { described_class.new(shop).front_of(_1)&.posture }
    expect(fronts).to eq("public" => nil, "protected" => "public", "private" => "protected")
    ends = railed_tenant!("ends", "public", "private")
    expect(ends.all_rails.map { described_class.new(ends).front_of(_1) }).to eq([ nil, nil ])
    one = new_tenant!("one")
    expect(described_class.new(one).front_of(one.rail)).to be_nil
    half = railed_tenant!("half", "public", "protected", ready: %w[protected])
    expect(described_class.new(half).front_of(half.all_rails.last)).to be_nil # nothing there yet to open it to
  end

  it "opens an exposed port in a change of its own, and has it exposed once that is applied" do
    change, = expose(web, "https", "443")
    expect(change).to have_attributes(kind: "access", root: "network", title: "Expose https on web-1", state: "proposing")
    expect(change.exposure).to include("operation" => "expose", "vm" => "web-1", "host" => "web-1.example.net", "name" => "https", "ports" => [ "443" ], "opens" => [ { "id" => match(/\Ao\h{6}\z/), "from" => "shop/public" } ])
    id = change.exposure["opens"].sole["id"]
    expect(file(change).body).to include(%("web-1" = { rail = "shop/protected", host = "web-1.example.net"), %(openings = [\n    { id = "#{id}", rail = "shop/public", vm = "web-1", port = "https" },))
    expect(web.port_exposures).to be_empty
    expect(ExposeRequest.pending(shop, web)).to eq(change)

    # Its approval names one port, so no other change joins it, and nothing is exposed beside it.
    expect(ChangeRequest.joinable?(change)).to be(false)
    _, second = expose(db, "postgres", "5432")
    expect(second.errors.full_messages.to_sentence).to eq("Change ##{change.id} exposes a port on web-1: change shop's rules once it's applied.")

    2.times { apply(change) } # as when it is applied again
    expect(web.port_exposures.sole).to have_attributes(name: "https", ports: [ "443" ])
    expect(AuditEvent.where(action: Audit::Actions::EXPOSURE_ADDED).count).to eq(1)
    expect(described_class.of("shop", "web-1", "https").sole).to include("from" => "shop/public")
  end

  it "leaves nothing exposed when it is rejected" do
    change, = expose(web, "https", "443")
    change.update_columns(state: "waiting_for_approval")
    expect(change.reject!(actor: operator)).to be_truthy
    expect([ web.port_exposures.count, described_class.of("shop", "web-1") ]).to eq([ 0, [] ])
    expect(expose(web, "https", "443").first).to be_a(ChangeRequest)
  end

  it "closes it in a change too, with all that only it used, and keeps the port exposed until then" do
    apply(expose(web, "https", "443").first)
    apply(expose(db, "postgres", "5432").first)
    change, = expose(web, "https", nil, operation: "remove")
    expect(change).to have_attributes(title: "Stop exposing https on web-1", state: "proposing")
    expect(file(change).state).to include("vms" => { "db-1" => anything }, "openings" => [ include("vm" => "db-1", "from" => "shop/protected") ])
    expect(web.port_exposures.count).to eq(1)
    apply(change)
    expect(web.port_exposures.count).to eq(0)
    last, = expose(db, "postgres", nil, operation: "remove")
    expect(last.file_operations).to eq([ [ :delete, "tf-config/projects/network/access_tenant_shop.tf" ] ])
  end

  it "saves at once where nothing is in front, as before" do
    edge = on_rail!(shop, "edge-1", "public")
    one = new_tenant!("one")
    app = Instance.create!(tenant: "one", name: "app-1", address: "module.app-1", in_git: true, in_state: true, network: "tenant", dns_name: "app-1.example.net", observed_at: Time.current)
    single = railed_tenant!("single", "protected")
    [ edge, app, on_rail!(single, "solo-1", "protected") ].each { expect(expose(_1, "https", "443").first).to be_a(PortExposure) }
    expect(ChangeRequest.where(kind: "access")).to be_empty
    expect(one.rail.long_key?).to be(false)
  end

  it "says why it can't be exposed now" do
    lost = on_rail!(shop, "lost-1", nil)
    expect(expose(lost, "https", "443").last.errors.full_messages).to eq([ "The console doesn't know yet which rail lost-1 is on. Refresh it first." ])
    web.update!(dns_name: nil)
    expect(expose(web, "https", "443").last.errors.full_messages).to eq([ "web-1 has no DNS record yet: expose it once it has one." ])
    web.update!(dns_name: "web-1.example.net")
    allow(ChangeRequest).to receive(:propose!).and_raise(ActiveRecord::RecordNotUnique)
    expect(expose(web, "https", "443").last.errors.full_messages).to eq([ "Another change for shop's rules was opened just now: open it from Activity, or try again." ])
  end

  it "is refused in the file for any other direction, tenant or port, and twice" do
    build = ->(**opening) do
      vms = { "web-1" => { "host" => "web-1.example.net", "rail" => "shop/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } },
              "db-1" => { "host" => "db-1.example.net", "rail" => "shop/private", "ports" => { "pg" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } }
      openings = [ { "id" => "o000001", "from" => "shop/public", "vm" => "web-1", "port" => "https" } ]
      openings << openings.first.merge("id" => "o000002", **opening.stringify_keys) if opening.any?
      Generated::TenantAccessFile.new(tenant: "shop", state: { "tenant" => "shop", "vms" => vms, "openings" => openings })
    end
    shop
    expect(build.call.state["openings"].size).to eq(1)
    expect(build.call(from: "shop/protected", vm: "db-1", port: "pg").state["openings"].size).to eq(2)
    { { vm: "db-1", port: "pg" } => "goes from public to private, which no rail may", { from: "shop/private" } => "goes from private to protected", { from: "ci/public" } => "must be from a rail of tenant shop's",
      { port: "ssh" } => "which the file doesn't declare", { id: "x" } => "an opening needs an id", { from: "shop/public" } => "a port is opened once to a rail" }.each do |opening, why|
      expect { build.call(**opening) }.to raise_error(ArgumentError, /#{Regexp.escape(why)}/), why
    end
  end

  describe "a rail that becomes ready after others" do
    let(:shop) { railed_tenant!("shop", "public", "protected", "private", ready: %w[protected]) }

    it "opens what is exposed already, on it and behind it, each listed in its change" do
      expect(expose(web, "https", "443").first).to be_a(PortExposure) # nothing in front of it yet
      PortExposure.create!(instance: on_rail!(shop, "web-2", "protected"), name: "ssh", ports: [ "22" ], protocol: "TCP")
      rail = shop.all_rails.first
      shop.write_rail!(rail, interface_identifier: "opt40")
      change = shop.propose_assigned!(actor: operator)
      expect(change).to have_attributes(kind: "tenant", tenant_step: "assign", title: "Tenant shop: rules on opt40")
      expect(change.files.map { _1.keys.sole }).to eq(%w[tenants tenant_access])
      openings = change.tenant_access_for("shop")["openings"]
      expect(openings.map { _1.values_at("from", "vm", "port") }).to eq([ %w[shop/public web-1 https], %w[shop/public web-2 ssh] ])
      expect(change.opens).to eq(openings.pluck("id"))

      # Its own interface alone, until its rules are on main: another tenant's change never carries it.
      interfaces = ->(entries) { entries.to_h { [ _1["key"], _1["interface"] ] } }
      expect(interfaces.(change.files.first.dig("tenants", "entries"))).to include("shop/public" => "opt40", "shop/protected" => be_present, "shop/private" => nil)
      expect(interfaces.(Tenant.file_entries)).to include("shop/public" => nil, "shop/protected" => be_present)

      # What is exposed meanwhile would be missing from it.
      expect(expose(web, "metrics", "9100").last.errors.full_messages.to_sentence).to eq("Change ##{change.id} makes a rail of shop's ready: expose ports once it's done.")
      expect(shop.reload.rails_ready!(change).map(&:posture)).to eq([ "public" ])
      expect(shop.reload.ready_rails.map(&:posture)).to eq(%w[public protected])
    end

    it "brings nothing when nothing is exposed, and stops nothing meanwhile" do
      shop.write_rail!(shop.all_rails.first, interface_identifier: "opt40")
      expect(shop.propose_assigned!(actor: operator).files.map { _1.keys.sole }).to eq([ "tenants" ])
      expect(shop.reload).to have_attributes(state: "ready", ready?: true)
      expect(shop.stuck_rails.map(&:posture)).to eq(%w[public private])
      expect(shop.waiting_rails.map(&:posture)).to eq([ "private" ])
      expect(VmRequest.refusal(shop)).to be_nil
      ChangeRequest.update_all(state: "applied")
      state_bucket!
      cloudflare_checked!("example.net")
      expect(TenantRequest.refusal.to_s).not_to include("shop")
    end
  end

  it "opens, for a rail that becomes ready, each port only of the instances behind it" do
    tenant = railed_tenant!("blog", "public", "protected", "private", ready: %w[protected private])
    web, db = on_rail!(tenant, "blog-web", "protected"), on_rail!(tenant, "blog-db", "private")
    [ web, db ].each { PortExposure.create!(instance: _1, name: "https", ports: [ "443" ], protocol: "TCP") }
    entry = described_class.new(tenant.reload).for_rails([ tenant.all_rails.first ]).sole
    expect(entry.dig("tenant_access", "state", "openings").map { _1.slice("from", "vm") }).to eq([ { "from" => "blog/public", "vm" => "blog-web" } ])
  end
end

require "rails_helper"

# Putting an app online in one change (ONLINE-ONE-CHANGE, FR-6.8, FR-6.9): which tunnels it is offered, what has to be allowed for each,
# what the change writes, and what refuses it.
RSpec.describe OnlineRequest do
  let(:operator) { create(:operator) }
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let!(:payments) { new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt8") }
  let!(:web) { app!("payments", "web-1") }

  def request(**params) = described_class.new(instance: web, params: { hostname: "shop", **params })

  def edge!(tenant = "edge", posture: "public", name: "edge-1", tunnel: "edge", **)
    new_tenant!(tenant, posture:, root_written: true, interface_identifier: "opt9") unless Tenant.by_key(tenant)
    app!(tenant, name).tap { tunnel_on!(_1, name: tunnel, **) }
  end

  def keys(request) = request.tunnels.map(&:key)

  # The change, or the errors.
  def submitted(request) = request.submit!(actor: operator) || request.errors.full_messages

  def ways(change) = change.reach_rules.map { _1.slice("tenant", "from", "vm", "port", "alias", "opening") }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "a" * 40)
    cloudflare_for_apps!("example.net", "example.org")
    state_bucket!
    %w[Cloudflare Debian].each { OpnsenseAlias.create!(name: _1, alias_type: "host", seen_at: Time.current) }
    allow_list!
  end

  describe "the tunnels" do
    it "are the one on its instance first, then its tenant's, then another's that may reach it, and a new one last" do
      edge!
      jobs = app!("payments", "jobs-1")
      expect(keys(request)).to eq(%w[edge/edge-1 new/web-1 new/jobs-1])
      expect(request.tunnel).to have_attributes(key: "edge/edge-1", name: "edge", new: false)
      tunnel_on!(jobs, name: "payments")
      expect(keys(request)).to eq(%w[payments/jobs-1 edge/edge-1 new/web-1])
      expect(request.tunnels.last.name).to eq("web-1") # payments is taken
      tunnel_on!(web, name: "web")
      expect(keys(request)).to eq(%w[payments/web-1 payments/jobs-1 edge/edge-1])
    end

    it "leaves out one that may never reach it, and one of a legacy tenant" do
      payments.update!(posture: "private")
      edge!
      edge!("office", posture: "protected", name: "office-1", tunnel: "office")
      edge!("legacy/fleet", name: "old-1", tunnel: "old")
      expect(keys(request)).to eq(%w[office/office-1 new/web-1])
      old = app!("legacy/fleet", "fleet-web", network: "private")
      expect(described_class.new(instance: old).tunnels.map(&:key)).to eq(%w[legacy/fleet/old-1 new/fleet-web])
    end

    it "puts a new one where its system takes it, and says why it isn't on the app's own" do
      web.update!(family: "ubuntu2604")
      expect(request.refusal).to eq("A tunnel needs a Debian instance.")
      app!("payments", "jobs-1")
      expect([ keys(request), request.new_elsewhere, request.refusal ]).to eq([ [ "new/jobs-1" ], "A tunnel needs Debian, and web-1 runs #{ImageFamilies['ubuntu2604'].label}.", nil ])
      web.update!(family: "debian13")
      expect(request.new_elsewhere).to be_nil
    end

    it "puts a new one on the public rail of a tenant that has one, where that reaches the app" do
      shop = railed_tenant!("shop", "public", "protected", "private")
      app = on_rail!(shop, "shop-web", "protected", family: "debian13")
      expect(described_class.new(instance: app).tunnels.map(&:key)).to eq(%w[new/shop-web])
      on_rail!(shop, "shop-edge", "public", family: "debian13")
      expect(described_class.new(instance: app).tunnels.map(&:key)).to eq(%w[new/shop-edge])
      db = on_rail!(shop, "shop-db", "private", family: "debian13")
      expect(described_class.new(instance: db).tunnels.map(&:key)).to eq(%w[new/shop-db new/shop-web])
    end
  end

  it "offers the zones that Add route does" do
    edge = edge!
    expect(request.zones).to eq(TunnelRoute.new(instance: edge, operation: "add").zones).and eq(%w[example.net example.org])
    expect(request(tunnel: "new/web-1").zones).to eq(%w[example.net example.org])
    expect(submitted(request(zone: "example.org")).tunnel_values).to include("routes" => [ "shop.example.org" ], "zones" => { "shop.example.org" => { "name" => "example.org", "id" => Digest::MD5.hexdigest("example.org") } })
  end

  describe "the change" do
    it "goes through another tenant's tunnel, with the way to the app, its port exposed and its sign-in" do
      edge!(routes: [ { "hostname" => "status.example.net", "vm" => "edge-1", "port" => 80, "scheme" => "http" } ])
      expect(request.reach.open.map { [ _1.to, _1.state, _1.target.slice("tenant", "port") ] }).to eq([ [ "web-1", :missing, { "tenant" => "payments", "port" => "https" } ] ])
      change = submitted(request)
      expect(change).to have_attributes(kind: "services", root: "edge", title: "Put shop.example.net online", roots: %w[payments edge], planned_roots: %w[network payments edge], instance_name: "edge-1")
      expect(change.recorded_paths).to eq(%w[tf-config/tenants/edge/instance_edge-1.services.yml tf-config/tenants/edge/instance_edge-1.tunnel.tf tf-config/tenants/payments/access_control_web-1.tf tf-config/tenants/payments/variables.tf
                                             tf-config/projects/network/access_tenant_payments.tf])
      expect(change.tunnel_values["routes"]).to eq(%w[shop.example.net status.example.net])
      expect(change.online).to eq("tenant" => "payments", "instance" => "web-1", "hostname" => "shop.example.net", "port" => 443, "scheme" => "https", "new_tunnel" => false, "sign_in" => { "allow" => "owner-only", "session" => "24h" },
                                  "exposes" => { "name" => "https", "ports" => [ "443" ], "protocol" => "TCP" })
      expect(ways(change)).to eq([ { "tenant" => "payments", "from" => "edge", "vm" => "web-1", "port" => "https" } ])
      expect(web.port_exposures).to be_empty # until its rules are applied
      change.reach_opened!
      2.times { change.expose_online! }
      expect(web.port_exposures.sole.label).to eq("443/tcp")
      expect(AuditEvent.where(action: Audit::Actions::EXPOSURE_ADDED).count).to eq(1)
    end

    it "installs a tunnel with what it must reach, on the app's own instance with no way to allow" do
      expect(request.reach.open.map(&:to)).to eq([ "Cloudflare", "Cloudflare's API", "Debian" ])
      change = submitted(request(sign_in: "none", port: "8080", scheme: "http"))
      expect(change).to have_attributes(root: "payments", roots: [ "payments" ], signs_in?: false)
      expect(change.recorded_paths).to eq(%w[tf-config/tenants/payments/instance_web-1.services.yml tf-config/tenants/payments/instance_web-1.tunnel.tf tf-config/projects/network/access_tenant_payments.tf])
      expect(change.tunnel_values).to include("tunnel_name" => "payments", "install" => true, "routes" => [ "shop.example.net" ])
      expect(change.online).to include("new_tunnel" => true, "scheme" => "http", "port" => 8080).and(satisfy { !_1.key?("sign_in") && !_1.key?("exposes") })
      expect(ways(change).map { _1["alias"] }).to eq(%w[Cloudflare Cloudflare Debian])
    end

    it "opens the app's port to a new tunnel on the rail in front, in the one file with what that must reach" do
      shop = railed_tenant!("shop", "public", "protected")
      app = on_rail!(shop, "shop-web", "protected", family: "debian13")
      on_rail!(shop, "shop-edge", "public", family: "debian13")
      change = submitted(described_class.new(instance: app, params: { hostname: "shop" }))
      expect(change).to have_attributes(root: "shop", roots: [ "shop" ], reach_files: [ have_key("tenant_access") ])
      expect(ways(change)).to eq([ { "tenant" => "shop", "alias" => "Cloudflare" }, { "tenant" => "shop", "from" => "shop/public", "vm" => "shop-web", "port" => "https", "opening" => true } ])
      expect(change.tenant_access_for("shop")["egress"].sole).to include("rail" => "shop/public")
    end

    it "exposes the port to the rail in front too, as exposing it by itself does" do
      edge!
      shop = railed_tenant!("shop", "public", "protected")
      app = on_rail!(shop, "shop-web", "protected", family: "debian13")
      change = submitted(described_class.new(instance: app, params: { hostname: "shop", port: "8443" }))
      expect(ways(change)).to contain_exactly({ "tenant" => "shop", "from" => "edge", "vm" => "shop-web", "port" => "port-8443" }, { "tenant" => "shop", "from" => "shop/public", "vm" => "shop-web", "port" => "port-8443", "opening" => true })
    end

    it "asks for no way that is there, in another tenant or on the rail in front, nor on the app's own network" do
      edge!
      web.port_exposures.create!(name: "web", ports: %w[80 443], protocol: "TCP")
      rules_on_main!(payments, vms: { "web-1" => { "host" => web.dns_name, "ports" => { "web" => { "ports" => %w[80 443], "protocol" => "TCP" } } } },
                               rules: [ { "id" => "r000001", "from" => "tenant", "source" => "edge", "targets" => [ { "id" => "t000001", "vm" => "web-1", "port" => "web" } ] } ])
      expect(request.reach.in_place.map(&:to)).to eq([ "web-1" ])
      expect(submitted(request)).to have_attributes(reach: nil, roots: %w[payments edge])

      shop = railed_tenant!("shop", "public", "protected")
      app = on_rail!(shop, "shop-web", "protected")
      front = on_rail!(shop, "shop-edge", "public")
      beside = on_rail!(shop, "shop-jobs", "protected")
      [ front, beside ].each { tunnel_on!(_1, name: _1.name) }
      rules_on_main!(shop, vms: { "shop-web" => { "host" => app.dns_name, "rail" => "shop/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
                           openings: [ { "id" => "o000001", "from" => "shop/public", "vm" => "shop-web", "port" => "https" } ])
      app.port_exposures.create!(name: "https", ports: [ "443" ], protocol: "TCP")
      at = ->(tunnel) { described_class.new(instance: app, params: { hostname: "a", tunnel: }).reach }
      expect(at.("shop/shop-edge").in_place.map(&:to)).to eq([ "shop-web" ])
      expect(at.("shop/shop-jobs").rows).to be_empty
    end

    it "names what it exposes by its port, and takes another name where that is taken" do
      edge!
      web.port_exposures.create!(name: "https", ports: [ "9443" ], protocol: "TCP")
      expect(submitted(request).online["exposes"]["name"]).to eq("port-443")
    end

    it "leaves out what isn't ticked, and says what an instance without a DNS record is waiting for" do
      edge!
      expect(submitted(request(reach: { "app" => { "on" => "0" } }))).to have_attributes(reach: nil)
      ChangeRequest.last.update_columns(state: "rejected")
      web.update!(dns_name: nil)
      expect(request.reach.open.sole.note).to eq("web-1 has no DNS record yet. Refresh once it has one.")
    end
  end

  describe "who signs in" do
    it "uses its own list when it makes one, saved with the change or not at all" do
      AccessAllowList.destroy_all
      edge!
      expect(request.list_name).to eq("owner-only")
      expect(submitted(request)).to eq([ "Give the first allow list an email address." ])
      expect(submitted(request(email: "jane@example.com", session: "7d"))).to include(start_with("Pick a session"))
      expect(AccessAllowList.count).to eq(0)
      expect(submitted(request(email: "Jane@example.com")).online["sign_in"]["allow"]).to eq("owner-only")
      expect(AccessAllowList.sole.addresses).to eq([ "jane@example.com" ])
    end

    it "makes another list beside those there are" do
      edge!
      other = { allow: described_class::NEW_LIST, email: "jane@example.com" }
      expect(submitted(request(**other))).to eq([ "Name the new allow list." ])
      expect(submitted(request(**other, list_name: "owner-only"))).to eq([ "There is an allow list owner-only already: choose it, or give the new one another name." ])
      expect(submitted(request(**other, list_name: "team")).online["sign_in"]["allow"]).to eq("team")
    end

    it "keeps what the instance protects, and writes no variables where its tenant has Access already" do
      edge!
      change = ChangeRequest.create!(root: "payments", kind: "access_control", title: "x", state: "applied", merge_sha: "b" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator),
                                     files: [ { "access_control" => { "tenant" => "payments", "name" => "web-1", "hostnames" => [ { "hostname" => "old.example.net", "allow" => "owner-only", "session" => "6h", "bypass" => [] } ] } } ])
      expect(AccessControl.new(web).main).to eq(change.files.first["access_control"]["hostnames"])
      change = submitted(request)
      expect(change.sign_in_files.sole["access_control"]["hostnames"].map { _1["hostname"] }).to eq(%w[old.example.net shop.example.net])
      expect(AccessControl.new(web).pending_change).to eq(change)
      expect(AccessControl.claims["shop.example.net"]).to eq([ "tf-config/tenants/payments/access_control_web-1.tf" ])
      retire, rename = RetireRequest.new(instance: web), RenameRequest.new(instance: web, name: "web-2") # neither goes before it
      expect([ retire.send(:blocked_by_change).message, rename.send(:open_change) ]).to eq([ "Change ##{change.id} puts web-1 online: finish it first.", change ])
    end

    it "isn't by email while the token can't manage sign-ins, or in a legacy tenant: None is then chosen by hand" do
      edge!
      cloudflare_for_apps!(missing: true)
      expect(request).to have_attributes(sign_in: nil, sign_in_refusal: start_with("Test the Cloudflare integration"))
      expect(submitted(request)).to eq([ "Choose how people sign in." ])
      expect(submitted(request(sign_in: "email"))).to eq([ request.sign_in_refusal ])
      expect(submitted(request(sign_in: "none"))).to have_attributes(signs_in?: false)
      old = app!("legacy/fleet", "fleet-web", network: "private")
      cloudflare_for_apps!
      expect(described_class.new(instance: old).sign_in_refusal).to eq("It needs a new tenant: move fleet-web into one first")
    end
  end

  describe "refusals" do
    it "says what has to be done first" do
      expect(described_class.new(instance: web).tap { web.update!(in_state: false) }.refusal).to eq("web-1 isn't created yet.")
      web.update!(in_state: true)
      cloudflare_checked!("example.net")
      expect(request.refusal).to start_with("Cloudflare's last test didn't look for tunnels")
      expect(submitted(request)).to eq([ request.refusal ])
      cloudflare_for_apps!
      allow(StoredCatalog).to receive(:catalog).and_raise(ServiceCatalog::Invalid, "x")
      expect(request.refusal).to eq("Main's services aren't known yet: refresh first.")
      allow(StoredCatalog).to receive(:catalog).and_call_original
      change = submitted(request)
      expect([ request.refusal, request.open_change ]).to eq([ "Change ##{change.id} puts web-1 online: finish it first.", change ])
      expect([ ChangeRequest.for_tenant("payments", []), ChangeRequest.open_on("payments") ]).to all(include(change))
    end

    it "takes only a tunnel that is offered, and Add route's and Protect a hostname's checks both hold" do
      edge!(routes: [ { "hostname" => "status.example.net", "vm" => "edge-1", "port" => 80, "scheme" => "http" } ])
      expect(submitted(request(tunnel: "edge/none"))).to eq([ "Choose a tunnel that can reach web-1." ])
      expect(submitted(request(hostname: "status"))).to eq([ "status.example.net is already a route: edit it instead." ])
      expect(submitted(request(hostname: "web-1"))).to eq([ "Hostname web-1.example.net is web-1's DNS name. Choose another" ])
      expect(submitted(request(port: "x"))).to eq([ "Port must be a port from 1 to 65535" ])
      cloudflare_for_apps!(apps: [ "shop.example.net" ])
      expect(submitted(request)).to eq([ "Cloudflare already has an Access application for this hostname, made outside op-works. Remove it in Cloudflare first, then try again." ])
    end

    it "doesn't take a hostname from another tunnel to one that isn't there yet" do
      zones = Integration.for("cloudflare")
      zones.update_columns(check_results: zones.check_results.each { _1["zone"]&.merge!("tunneled" => { "shop.example.net" => "x.cfargotunnel.com" }) })
      expect(submitted(request)).to eq([ "Hostname goes through another tunnel now, and only a tunnel that is there can take it over" ])
    end

    it "opens nothing when another change took the sign-in or the tunnel meanwhile" do
      edge!
      asked = request
      expect(asked).to be_valid
      allow_any_instance_of(AccessControlRequest).to receive(:valid?).and_wrap_original { |was| was.call && caller.none? { |line| line.include?("sign_in_parts") } } # rubocop:disable RSpec/AnyInstance
      expect(asked.submit!(actor: operator)).to be_nil
      expect(ChangeRequest.where(state: "proposing")).to be_empty
    end

    it "holds a change to what its files do" do
      edge!
      change = submitted(request)
      bad = ->(**said) { change.dup.tap { _1.online = change.online.merge(said.deep_stringify_keys) }.tap(&:validate).errors[:online] }
      expect(bad.()).to be_empty
      expect([ bad.(port: 80), bad.(instance: "db-1"), bad.(hostname: "a.example.net"), bad.(tenant: "edge"), bad.(sign_in: nil), bad.(sign_in: { allow: "x", session: "24h" }) ]).to all(be_present)
      expect(change.dup.tap { _1.online = nil }.tap(&:validate).errors[:online]).to be_present
    end
  end
end

require "rails_helper"

# Put an app online, from its Overview (ONLINE-ONE-CHANGE, FR-6.8, FR-6.9; mockups online-*.html): the internet's row, the form and what it
# opens, and what is said in the button's place.
RSpec.describe "Putting an app online", :signed_in, type: :request do
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let!(:web) do
    new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt8")
    app!("payments", "web-1")
  end
  let!(:edge) do
    new_tenant!("edge", posture: "public", root_written: true, interface_identifier: "opt9")
    app!("edge", "edge-1")
  end

  def page = Nokogiri::HTML(response.body)

  def row
    get instance_path(web)
    page.css(".on-net").map { |li| [ li.at_css("strong"), li.at_css("small"), li.at_css("a") ].compact.map { _1.text.squish } }
  end

  def dialog(**asked)
    get instance_path(web, dialog: "online", online: asked.presence)
    page.at_css("#online_dialog")
  end

  def options(id) = page.css("#online_#{id} option").map(&:text)

  def chosen(id) = page.at_css("#online_#{id} option[selected]")&.text

  def rows = page.css("#reach li").reject { _1.key?("hidden") }.map { _1.text.squish }

  def put(**form) = post(put_online_instance_path(web), params: { online: { hostname: "shop", port: "443", scheme: "https", sign_in: "email", **form } })

  before do
    StoredCatalog.record!(catalog:, commit_sha: "a" * 40)
    cloudflare_for_apps!
    state_bucket!
    allow_list!("owner-only", "jane@example.com", "joe@example.com")
    tunnel_on!(edge, name: "edge")
    %w[Cloudflare Debian].each { OpnsenseAlias.create!(name: _1, alias_type: "host", seen_at: Time.current) }
  end

  it "opens one change from the form, through the tunnel that is there" do
    expect(row).to eq([ [ "Internet", "Not online", "Put online" ] ])
    dialog
    expect(page.at_css("#online_dialog h2").text).to eq("Put web-1 online")
    expect([ options("tunnel"), chosen("tunnel"), options("allow"), options("session").first ]).to eq([ [ "edge, on edge-1", "A new one, on web-1" ], "edge, on edge-1", [ "owner-only, 2 addresses", "New list…" ], "24 hours" ])
    expect(page.at_css(".on-host").text.squish).to eq(".example.net")
    expect(page.at_css("#online_sign_in_email").key?("checked")).to be(true)
    expect(page.at_css("#reach_part h3").text).to eq("What edge can't reach yet")
    expect(rows).to eq([ "web-1 Where the hostname leads Without it the hostname leads nowhere. In payments, which then takes traffic from edge web-1 443" ])
    expect(page.at_css("#reach_rest").text.squish).to start_with("Allowed in this change, for every instance in edge.")

    put(tunnel: "edge/edge-1", allow: "owner-only", session: "6h", reach: { app: { on: "1" } })
    change = ChangeRequest.order(:id).last
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to eq("Putting shop.example.net online. It needs your approval once it is ready.")
    expect([ change.online["sign_in"], change.reach_rules.size ]).to eq([ { "allow" => "owner-only", "session" => "6h" }, 1 ])
    expect(row).to eq([ [ "Internet", "Not online yet", "In change ##{change.id}" ] ])
    expect(dialog).to be_nil
  end

  it "asks for what a new tunnel must reach when that is chosen, as the script does" do
    dialog(tunnel: "new/web-1", port: "8080", hostname: "docs")
    expect([ chosen("tunnel"), page.at_css("#online_port")["value"], page.at_css("#reach_part h3").text ]).to eq([ "A new one, on web-1", "8080", "What payments can't reach yet" ])
    expect(rows.map { _1[/\A(?:Cloudflare's API|\w+)/] }).to eq([ "Cloudflare", "Cloudflare's API", "Debian" ])
    dialog(tunnel: "edge/edge-1", port: "8080", hostname: "docs")
    expect(rows.sole).to include("Where docs.example.net leads").and end_with("web-1 8080")
  end

  it "shows every zone that the tunnel serves" do
    cloudflare_for_apps!("example.net", "example.org")
    dialog(zone: "example.org")
    expect([ options("zone"), chosen("zone") ]).to eq([ %w[example.net example.org], "example.org" ])
  end

  it "asks for the first address while there is no list" do
    AccessAllowList.destroy_all
    dialog
    expect(page.at_css("label[for=online_email]").parent.text.squish).to eq("Who can sign in Saved as the list owner-only. Add more later.")
    put(tunnel: "edge/edge-1", allow: "/new", email: "jane@example.com")
    expect(AccessAllowList.sole).to have_attributes(name: "owner-only", addresses: [ "jane@example.com" ])
  end

  it "shows what was refused under its field, with the rest as it was sent" do
    put(tunnel: "edge/edge-1", hostname: "web-1", port: "no", sign_in: "none", scheme: "http", reach: "x")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.css(".field-error").map(&:text).compact_blank).to eq([ "Hostname web-1.example.net is web-1's DNS name. Choose another" ])
    expect([ page.at_css("#online_port")["value"], chosen("scheme"), page.at_css("#online_sign_in_none").key?("checked") ]).to eq([ "no", "HTTP", true ])
    expect(page.at_css("#online_dialog [role=alert]")).to be_nil
    put(tunnel: "edge/gone")
    expect(page.at_css("#online_dialog [role=alert]").text.squish).to eq("Nothing was opened. Choose a tunnel that can reach web-1.")
    expect(ChangeRequest.where(state: "proposing")).to be_empty
  end

  it "says why the app's own rules can't take one now, where the button was" do
    open = ChangeRequest.new(root: "network", kind: "access", title: "x", state: "waiting_for_approval", files: [ { "tenant_access" => { "tenant" => "payments", "state" => { "tenant" => "payments", "vms" => {}, "rules" => [], "egress" => [] } } } ],
                             target_path: Generated::TenantAccessFile.path_for("payments"), **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
    dialog
    expect([ page.at_css(".svc-df #reach_busy a")["href"], page.at_css(".svc-df button[type=submit]").key?("hidden"), page.at_css("#reach_frame template").text.squish ]).to eq([ change_request_path(open), true, "Another change to payments's rules isn't done yet." ])
  end

  describe "the button's place" do
    def needs = row.sole.last.then { |words| [ words, page.at_css("#online_needs a")&.[]("href") ] }

    it "says what is missing, linked to where it is put right" do
      settings = edit_integration_path("cloudflare")
      cloudflare_checked!("example.net")
      expect(needs).to eq([ "Test Cloudflare again", settings ])
      Integration.for("cloudflare").then { |found| found.update_columns(check_results: found.check_results + [ { "ok" => false, "text" => "#{Integrations::Checks::Cloudflare::NO_TUNNELS} of the account" } ]) }
      expect(needs).to eq([ "Cloudflare needs a permission", settings ])
      Integration.for("cloudflare").update_columns(credential_ciphertext: nil) if Integration.column_names.include?("credential_ciphertext")
      allow_any_instance_of(Integration).to receive(:set_up?).and_return(false) # rubocop:disable RSpec/AnyInstance
      expect(needs).to eq([ "Set up Cloudflare first", settings ])
    end

    it "says that a tunnel needs a Debian instance, and nothing at all of an instance that isn't made" do
      InstanceService.where(name: "edge-1").delete_all
      web.update!(family: "ubuntu2604")
      get instance_path(web)
      expect(page.at_css("#online_needs").text).to eq("A tunnel needs a Debian instance.")
      app!("payments", "jobs-1")
      dialog
      expect(page.at_css("#online_new_elsewhere").text).to start_with("A tunnel needs Debian, and web-1 runs Ubuntu")
      web.update!(in_state: false)
      expect(row).to be_empty
    end
  end

  describe "By email" do
    def off
      dialog
      [ page.at_css("#online_sign_in_email").key?("disabled"), page.css("input[name='online[sign_in]'][checked]").size, page.at_css("label:has(#online_sign_in_email) span").text.squish ]
    end

    it "is off with why, and nothing is chosen in its place" do
      cloudflare_for_apps!(missing: true)
      expect(off).to eq([ true, 0, "The Cloudflare token can't manage sign-ins. Add the permission" ])
      cloudflare_for_apps!(one_time_pin: false)
      expect(off).to eq([ true, 0, "Cloudflare can't send codes by email yet. See why" ])
      cloudflare_for_apps!
      allow(AccessControl).to receive(:bucket).and_return(nil)
      expect(off).to eq([ true, 0, "Set up the State bucket in Settings, Integrations first." ])
      put(tunnel: "edge/edge-1", sign_in: "")
      expect(page.at_css("#online_dialog [role=alert]").text).to include("Choose how people sign in.")
    end

    it "is off in a legacy tenant" do
      old = app!("legacy/fleet", "fleet-web", network: "private")
      get instance_path(old, dialog: "online")
      expect(page.at_css("label:has(#online_sign_in_email) span").text).to eq("It needs a new tenant: move fleet-web into one first")
    end
  end

  it "shows each hostname that leads to it, and who signs in" do
    InstanceService.find_by!(name: "edge-1").update!(services: { ServiceCatalog::TUNNEL => { "tunnel_name" => "edge", "routes" => %w[shop docs].map { { "hostname" => "#{_1}.example.net", "vm" => "web-1", "port" => 443, "scheme" => "https" } } } })
    ChangeRequest.create!(root: "payments", kind: "access_control", title: "x", state: "applied", merge_sha: "b" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator),
                          files: [ { "access_control" => { "tenant" => "payments", "name" => "web-1", "hostnames" => [ { "hostname" => "shop.example.net", "allow" => "owner-only", "session" => "6h", "bypass" => [] } ] } } ])
    expect(row).to eq([ [ "docs.example.net", "No sign-in, through edge-1" ], [ "shop.example.net", "Sign-in by email, through edge-1" ] ])
  end

  # TUNNEL-ORIGIN-CERT: main can have a route that the tunnel holds back.
  it "says that a hostname isn't online when the tunnel doesn't serve its route, or still leads it elsewhere" do
    routes = %w[docs shop].map { { "hostname" => "#{_1}.example.net", "vm" => "web-1", "port" => 443, "scheme" => "https" } }
    InstanceService.find_by!(name: "edge-1").update!(services: { ServiceCatalog::TUNNEL => { "tunnel_name" => "edge", "routes" => routes } })
    edge = TunnelRead.find_or_initialize_by(tenant: "edge", name: "edge-1")
    lives = ->(*served) { edge.update!(vm: edge.vm.to_h.merge("live" => { "routes" => served, "unchecked" => [], "renamed" => "", "at" => Time.current.utc.iso8601(6) })) }
    lives.(routes.first)
    expect(row).to eq([ [ "docs.example.net", "No sign-in, through edge-1" ], [ "shop.example.net", "Not online: its route isn't in place" ] ])
    lives.(routes.first.merge("port" => 8443), routes.last.merge("vm" => "db-1"))
    expect(row).to eq([ [ "docs.example.net", "No sign-in, through edge-1" ], [ "shop.example.net", "Still goes to db-1: its new route isn't in place" ] ])
    travel 1.minute
    Run.create!(job_type: "service_apply", parameters: {}, root: "edge", state: "succeeded", finished_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
    expect(row.last.last).to eq("No sign-in, through edge-1") # served since, for all that is known
  end

  describe "a hostname that main has, whose change isn't done" do
    let(:change) do
      put(tunnel: "edge/edge-1", allow: "owner-only")
      ChangeRequest.order(:id).last.tap do |change|
        change.update_columns(state: "failed", merge_sha: "c" * 40, merged_at: 1.minute.ago, failure: "x")
        InstanceService.find_by!(name: "edge-1").update!(services: change.files.first["services"]["services"]) # as a plan of main records it
      end
    end

    it "isn't online yet, in every state of the change, and says which change" do
      { "failed" => false, "waiting_for_approval" => false, "applying" => true, "proposing" => true }.each do |state, signed|
        change.update_columns(state:, approved_plan_hash: "h", approved_head_sha: "b" * 40, approved_by_label: "jane@example.com", approved_at: Time.current)
        change.signed_in! if signed
        expect(row).to eq([ [ "shop.example.net", "Not online yet", "In change ##{change.id}" ] ]), state
      end
      change.update_columns(state: "applied")
      expect(row).to eq([ [ "shop.example.net", "Sign-in by email, through edge-1" ] ])
    end

    it "never says that it signs in while that was never applied, whatever became of the change" do
      %w[rejected superseded].each do |state|
        change.update_columns(state:)
        expect(row).to eq([ [ "shop.example.net", "Its sign-in isn't in place" ] ])
      end
      other = ChangeRequest.create!(root: "payments", kind: "put_back", title: "Put payments back", state: "applied", files: [ { "put_back" => { "name" => nil } } ], **ChangeRequest.requested_by(operator))
      expect(row.sole.last).to eq("Sign-in by email, through edge-1") # that applied what main had
      other.update_columns(updated_at: 1.day.ago)
      expect(row.sole.last).to eq("Its sign-in isn't in place")
      cloudflare_for_apps!(apps: [ "shop.example.net" ])
      expect(row.sole.last).to eq("Sign-in by email, through edge-1") # as its last test found
    end

    it "says of a sign-in that was applied before the rest was given up that it is there" do
      change.signed_in!
      change.update_columns(state: "rejected")
      expect(row.sole.last).to eq("Sign-in by email, through edge-1")
      expect(AccessControl.new(web).in_place?("other.example.net")).to be(false)
    end
  end

  it "says whose certificate an HTTPS app must have" do
    dialog(hostname: "docs")
    expect(page.at_css("#online_certificate").text).to eq("Its certificate must be for docs.example.net")
    dialog
    expect(page.at_css("#online_certificate").text).to eq("Its certificate must be for this hostname")
  end

  it "names the app's own rail in front too, where the port opens to it with another tenant's" do
    shop = railed_tenant!("shop", "public", "protected")
    app = on_rail!(shop, "shop-web", "protected", family: "debian13")
    get instance_path(app, dialog: "online", online: { tunnel: "edge/edge-1" })
    expect(rows.sole).to include("In shop, which then takes traffic from edge and from its own public rail")
    app.port_exposures.create!(name: "https", ports: [ "443" ], protocol: "TCP")
    get instance_path(app, dialog: "online", online: { tunnel: "edge/edge-1" })
    expect(rows.sole).to include("In shop, which then takes traffic from edge shop-web")
  end

  it "comes back to the form after a sync of the aliases" do
    Integration.transaction { Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator) }
    post sync_aliases_path, params: { instance_id: web.id, online: "new/web-1" }
    expect(response).to redirect_to(instance_path(web, dialog: "online", online: { tunnel: "new/web-1" }))
  end

  it "says between a tenant's own rails which takes from which" do
    shop = railed_tenant!("shop", "public", "protected")
    app = on_rail!(shop, "shop-web", "protected", family: "debian13")
    on_rail!(shop, "shop-edge", "public", family: "debian13")
    get instance_path(app, dialog: "online", online: { tunnel: "new/shop-edge" })
    expect(rows.last).to include("On the protected rail, which then takes traffic from the public one")
  end
end

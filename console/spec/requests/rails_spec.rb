require "rails_helper"

# A tenant with several rails on screen (RAILS-CREATE, ADR 0026; mockups rails-*.html), and one with one, which looks as it
# always did.
RSpec.describe "Rails", :signed_in, type: :request do
  before do
    state_bucket!(actor: operator)
    cloudflare_checked!("example.net")
  end

  def page = Nokogiri::HTML(response.body)

  def said(node) = node.xpath(".//text()").map(&:text).join(" ").squish.gsub(" ,", ",")

  def text = said(page.at_css("main")) + page.css("dialog[open]").map { said(_1) }.join(" ")

  def words(css) = page.css(css).map { said(_1) }

  let(:shop) { railed_tenant!("shop", "public", "protected", "private") }
  let(:web) { on_rail!(shop, "web-1", "protected", ipv4: "10.27.192.2") }

  def openings_on_main!
    rules_on_main!(shop, vms: { "web-1" => { "host" => "web-1.example.net", "rail" => "shop/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
                         openings: [ { "id" => "o000001", "from" => "shop/public", "vm" => "web-1", "port" => "https" } ])
    PortExposure.create!(instance: web, name: "https", ports: [ "443" ], protocol: "TCP")
  end

  describe "Create tenant" do
    it "asks what will run in it, protected at first, and shows what each choice makes" do
      get new_tenant_path
      expect(page.css("input[name='tenant_request[postures][]'][checked]").map { _1["value"] }).to eq([ "protected" ])
      shown = page.css("[data-posture-preview-target=preview]").reject { _1["hidden"] }
      expect(said(shown.sole)).to eq("Room 13 instances Network Protected, 10.27.192.0/28 Reaches Only what you allow You can add a rail later. Its name can't be changed.")
      all = page.at_css("[data-postures='public protected private']").then { said(_1) }
      expect(all).to include("13 instances on each rail", "Public, 10.28.192.0/28", "Public reaches Protected, on ports you expose", "Protected reaches Private, on ports you expose")
      expect(page.at_css("[data-postures='public private']").then { said(_1) }).to end_with("Between them Nothing You can add a rail later. Its name can't be changed.")
      expect(page.at_css("[data-postures='']").then { said(_1) }).to eq("Choose what will run here.")
    end

    it "makes a rail of each, and refuses none and one that is used up" do
      post tenants_path, params: { tenant_request: { name: "blog", postures: %w[public protected] } }
      expect(response).to redirect_to(change_request_path(ChangeRequest.last))
      expect(Tenant.find_by!(key: "blog").all_rails.map(&:key)).to eq(%w[blog/public blog/protected])
      ChangeRequest.last.update_columns(state: "waiting_for_approval")
      ChangeRequest.last.reject!(actor: operator)
      post tenants_path, params: { tenant_request: { name: "blog", postures: [ "" ] } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(words("#tenant_request_postures_error")).to eq([ "Choose what will run here." ])
      allow(Tenants).to receive(:posture_for).and_call_original
      allow(Tenants).to receive(:posture_for).with("private").and_return(Tenants.posture_for("private").with(vlans: 2901..2901))
      railed_tenant!("full", "private")
      get new_tenant_path
      expect(page.at_css("#tenant_request_postures_private")["disabled"]).to be_present
      expect(text).to include("Private is full")
    end
  end

  describe "its page" do
    it "lists what another tenant reaches, by the rail it reaches" do
      railed_tenant!("ci", "public")
      web && rules_on_main!(shop, vms: { "web-1" => { "host" => "web-1.example.net", "rail" => "shop/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
                                  rules: [ { "id" => "r000001", "from" => "tenant", "source" => "ci/public", "targets" => [ { "id" => "t000001", "vm" => "web-1", "port" => "https" } ] } ])
      get tenant_path("shop")
      expect(words(".opens li")).to eq([ "Public to Protected Nothing yet", "Protected to Private Nothing yet", "Ci to Protected web-1 443" ])
    end

    it "shows what flows, room and instances by rail" do
      openings_on_main!
      on_rail!(shop, "lost-1", nil)
      get tenant_path("shop")
      expect(text).to include("Public, protected and private rails")
      expect(words(".opens li")).to eq([ "Public to Protected web-1 443", "Protected to Private Nothing yet" ])
      expect(words(".rooms li")).to eq([ "Public 0 of 13", "Protected 1 of 13", "Private 0 of 13" ])
      expect(words("h3.rail-h")).to eq([ "Public 10.28.192.0/28", "Protected 10.27.192.0/28", "Private 10.29.192.0/28", "Rail not read yet" ])
      expect(page.at_css("ul[aria-label=Protected]").text).to include("web-1")
      get tenant_path("shop", tab: "settings")
      expect(words(".rail-set li")).to eq([ "Public 10.28.192.0/28 · No instances Refresh its instances first: lost-1 may be on it", "Protected 10.27.192.0/28 · 1 instance Move or retire web-1 first", "Private 10.29.192.0/28 · No instances Refresh its instances first: lost-1 may be on it" ])
      expect(text).to include("t_shop_private")
      get tenant_path("shop", tab: "access")
      expect(response).to have_http_status(:ok)
    end

    it "is as it always was with one rail, whatever its key" do
      railed_tenant!("solo", "protected")
      get tenant_path("solo")
      expect(text).to include("Protected network, 10.27.192.0/28", "0 of 13 places used")
      expect(page.css(".rails, .rooms, .rail-h")).to be_empty
      expect(text).not_to match(/\brails?\b/)
      get tenant_path("solo", tab: "settings")
      expect(text).to include("t_solo_protected")
      expect(text.sub("Add a rail", "")).not_to match(/\brails?\b/)
    end

    it "says which rail isn't ready and how to finish it, and goes on without it" do
      half = railed_tenant!("half", "public", "protected", ready: %w[protected])
      half.update!(change_request: ChangeRequest.create!(root: "network", kind: "access", title: "x", state: "applied", files: [ { "delete" => Generated::TenantAccessFile.path_for("x") } ], **ChangeRequest.requested_by(operator)))
      half.await_assignment!("OPNsense refused the key", rail: half.all_rails.first)
      get tenant_path("half")
      expect(page.at_css("details#rail_public > summary .end").text).to eq("See how to finish it")
      expect(words(".opens li")).to eq([ "Public to Protected Nothing yet" ])
      expect(words("#rail_public .msg")).to eq([ "The public rail isn't ready. OPNsense didn't take its interface. Protected works." ])
      expect(text).to include("t_half_public", "OPNsense refused the key")
      expect(words(".rooms li")).to eq([ "Public Not ready", "Protected 0 of 13" ])
      expect(page.at_css(".btn[href*='request']")).to be_present
      get root_path
      expect(text).to include("Finish setting up half")
      get tenants_path
      expect(said(page.at_css("#tenant_#{half.id}"))).to include("Public and protected", "A rail isn't ready")

      post assign_tenant_path("half"), params: { step: "verify", rail: "public", interface: "lan" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#assign_interface_public_error")).to be_present
      post assign_tenant_path("half"), params: { step: "verify", rail: "public", interface: "opt77" }
      expect(Run.last.parameters).to eq("tenant" => "half", "step" => "verify", "interface" => "opt77", "rail" => "public")
      get tenant_path("half")
      expect(words("#rail_public .msg").sole).to include("The public rail isn't ready.")
    end

    it "is found and filtered by any of its rails, once" do
      shop
      get tenants_path(posture: "private")
      expect(page.css("li[id^=tenant_]").size).to eq(1)
      get search_path(q: "10.29.192.0")
      expect(text).to include("shop")
      get root_path
      expect(page.css("a[href='#{tenant_path("shop")}']")).to be_present
    end
  end

  describe "exposing a port" do
    it "says what it opens and that it needs approval, then shows it as pending until it is applied" do
      get instance_path(web, dialog: "expose")
      expect(text).to include("Protected rail", "What it opens Every instance on shop's public rail can reach it.")
      expect(page.at_css("#expose_dialog .drawer-foot").text).to include("Needs approval")
      post expose_instance_path(web), params: { expose_request: { name: "https", ports: "443", protocol: "TCP" } }
      change = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(change))
      get change_request_path(change)
      expect(text).to include("Expose https on web-1")
      expect(words(".chg-meta").first).to end_with("web-1 in shop")
      expect(page.at_css(".chg-meta a[href='#{instance_path(web)}']")).to be_present
      get instance_path(web)
      expect(words("#port-https").sole).to eq("443 https Pending For the public rail")
      expect(page.at_css("#port_menu_https")).to be_nil
    end

    it "closes it in a change too, whose page says what becomes of open connections" do
      openings_on_main!
      get instance_path(web, dialog: "unexpose", exposure: "https")
      expect(said(page.at_css("#unexpose_dialog"))).to include("The public rail can't reach it any more.", "Needs approval")
      post unexpose_instance_path(web), params: { expose_request: { name: "https" } }
      change = ChangeRequest.last
      change.update_columns(state: "waiting_for_approval", plan_hash: "x", plan_summary: { "plan_hash" => "x", "rows" => [], "effects" => [], "also" => [], "complete" => true }, closing: { "pairs" => [ {} ], "lasts" => false, "clears" => false })
      get change_request_path(change)
      expect(words("#open_connections")).to eq([ "Connections that are open stay open until they end" ])
      get instance_path(web)
      expect(words("#port-https").sole).to include("Closing", "The public rail")
      change.update_columns(state: "applied", closing: { "pairs" => [ {} ], "clears" => true, "done" => false })
      get change_request_path(change)
      expect(words("#open_connections")).to eq([ "Connections that were open may still be open. OPNsense didn't end them." ])
    end

    it "is saved at once on the public rail" do
      edge = on_rail!(shop, "edge-1", "public")
      get instance_path(edge, dialog: "expose")
      expect(text).not_to include("What it opens")
      post expose_instance_path(edge), params: { expose_request: { name: "https", ports: "443", protocol: "TCP" } }
      expect(response).to redirect_to(instance_path(edge, anchor: "network_heading"))
    end
  end

  it "keeps the port groups and VLANs of the ones it makes for Technical details" do
    change = TenantRequest.new(name: "blog", postures: %w[public protected]).submit!(actor: operator)
    rows = [ { "label" => "Rails", "value" => "Public and Protected" }, { "label" => "VLANs", "value" => "2", "lines" => [ "VLAN 2801, on igb2" ], "technical" => true } ]
    change.update_columns(state: "waiting_for_approval", plan_hash: "x", plan_summary: { "plan_hash" => "x", "rows" => rows, "effects" => [], "also" => [], "complete" => true })
    get change_request_path(change)
    expect(words("#change_story dt")).to eq([ "Rails" ])
    expect(words("#technical_details section[aria-labelledby=made_heading]")).to eq([ "What it makes VLANs VLAN 2801, on igb2" ])
  end

  it "tries each rail that waits again when none is said" do
    tenant = railed_tenant!("ci", "public", "protected", ready: [])
    tenant.update!(change_request: ChangeRequest.create!(root: "network", kind: "access", title: "x", state: "applied", files: [ { "delete" => Generated::TenantAccessFile.path_for("x") } ], **ChangeRequest.requested_by(operator)))
    post assign_tenant_path("ci"), params: { step: "assign" }
    expect(Run.last.parameters).to eq("tenant" => "ci", "step" => "assign")
    expect(flash[:notice]).to eq("Assigning t_ci_public and t_ci_protected in OPNsense again.")
  end

  describe "rules" do
    it "asks which rail is a source, and which an outbound rule is from" do
      PortExposure.create!(instance: web, name: "https", ports: [ "443" ], protocol: "TCP")
      railed_tenant!("ci", "public", "protected")
      get tenant_path("shop", tab: "access", drawer: "inbound")
      expect(page.css("input[name='tenant_access_request[source]'][value^=tenant]").map { _1["value"] }).to eq(%w[tenant:ci/public tenant:ci/protected tenant:shop/public tenant:shop/protected tenant:shop/private])
      expect(text).to include("ci, public", "web-1 · https 443/tcp Protected rail")
      OpnsenseAlias.record!([ { "name" => "Sentry", "type" => "host", "description" => "" } ])
      get tenant_path("shop", tab: "access", drawer: "outbound")
      expect(page.css("input[name='tenant_access_request[rail]']").map { [ _1["value"], _1["checked"].present? ] }).to eq([ [ "public", false ], [ "protected", true ], [ "private", false ] ])
      post change_tenant_access_path("shop"), params: { destination_type: "alias", tenant_access_request: { operation: "outbound", rail: "private", aliases: %w[Sentry], ports: "443", protocol: "TCP" } }
      expect(ChangeRequest.last.tenant_access_for("shop")["egress"].sole["rail"]).to eq("shop/private")
      get tenant_path("ci", tab: "access", drawer: "outbound")
      post change_tenant_access_path("ci"), params: { destination_type: "port", tenant_access_request: { operation: "outbound", rail: "protected", destination: "port:shop:web-1/https" } }
      expect(ChangeRequest.last.tenant_access_for("shop")["rules"].sole).to include("source" => "ci/protected") # joined the change that is open
    end
  end
end

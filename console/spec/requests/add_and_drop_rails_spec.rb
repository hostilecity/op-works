require "rails_helper"

# Adding a rail and dropping one, from a tenant's Settings (RAILS-ADD-DROP; mockups rails-settings.html, rails-add.html,
# rails-drop.html).
RSpec.describe "Adding and dropping rails", :signed_in, type: :request do
  before { state_bucket!(actor: operator) }

  def page = Nokogiri::HTML(response.body)
  def said(node) = node.xpath(".//text()").map(&:text).join(" ").squish.gsub(/ ([,.?])/, '\1')
  def settings(tenant, **query) = get(tenant_path(tenant.name, tab: "settings", **query))
  # What each rail's line ends with.
  def ways = page.css(".rail-set li").to_h { [ _1.at_css("strong").text, said(_1.elements.last).presence || _1.at_css("button").text ] }
  def dialog = page.at_css("dialog[open]")

  # The tenants file as main has it.
  def main_has!(tenant, interfaces: true)
    entries = Generated::TenantsFile.of(tenant.all_rails).entries.map { |entry| (interfaces ? entry : entry.merge(interface: nil)).stringify_keys }
    ChangeRequest.create!(root: "network", kind: "tenant", title: "x", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago, files: [ { "tenants" => { "tenant" => tenant.key, "step" => "assign", "entries" => entries } } ], **ChangeRequest.requested_by(operator))
  end

  let(:shop) { railed_tenant!("shop", "protected", "private") }
  let(:web) { on_rail!(shop, "web-1", "protected") }

  it "offers what a tenant doesn't have, with what each would open, and makes the one chosen" do
    PortExposure.create!(instance: web, name: "https", ports: [ "443" ], protocol: "TCP")
    settings(shop)
    expect(page.at_css("#add_rail")["href"]).to eq(tenant_path("shop", tab: "settings", dialog: "add_rail"))
    settings(shop, dialog: "add_rail")
    expect(said(dialog)).to include("Add a rail to shop", "Public Tunnels, runners and what faces the internet. Room 13 instances Network 10.28.192.0/28 What it opens Public reaches web-1 on 443, which is exposed. Needs approval Cancel")
    post tenant_rails_path("shop"), params: { posture: "public" }
    change = ChangeRequest.last
    expect(response).to redirect_to(change_request_path(change))
    settings(shop)
    expect(ways["Public"]).to eq("Being added, change ##{change.id}")
    expect(page.at_css("#add_rail")).to be_nil # it has all three
    get tenant_path("shop")
    expect(said(page.at_css("#rail_public .act-line"))).to eq("The public rail is being added. Protected and Private work. Change ##{change.id}")
    change.update_columns(state: "waiting_for_approval")
    change.reject!(actor: operator)
    expect(shop.reload.postures).to eq(%w[protected private])
  end

  it "adds one to a tenant with one rail, which says nothing of rails but that one can be added" do
    old = new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt9")
    settings(old)
    expect(said(page.at_css("section[aria-labelledby=tenant_network]"))).to include("Add a rail")
    expect(page.css(".rail-set")).to be_empty
    settings(old, dialog: "add_rail")
    expect(dialog.css("input[type=radio]").map { [ _1["value"], !_1["checked"].nil? ] }).to eq([ [ "public", true ], [ "private", false ] ])
    expect(dialog.css("[data-postures]").map { [ _1["data-postures"], _1["hidden"].nil? ] }).to eq([ [ "public", true ], [ "private", false ] ])
    post tenant_rails_path("payments"), params: { posture: "protected" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(said(dialog.at_css("[role=alert]"))).to eq("Choose a rail.")
    expect(old.reload).not_to be_railed
  end

  it "says why none can be added now" do
    open = main_has!(shop)
    open.update_columns(state: "waiting_for_approval", merge_sha: nil, merged_at: nil)
    settings(shop)
    expect(page.at_css("#add_rail_refused").text).to eq("Finish change ##{open.id} first")
    expect(ways["Private"]).to eq("Change ##{open.id} comes first")
    post tenant_rails_path("shop"), params: { posture: "public" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(TenantRail.where(posture: "public")).to be_empty
    open.update_columns(state: "rejected")
    half = railed_tenant!("half", "public", "protected", ready: %w[protected])
    settings(half)
    expect(page.at_css("#add_rail_refused").text).to eq("Finish the public rail first")
    allow(Tenant).to receive(:next_free).and_return(nil)
    settings(shop, dialog: "add_rail")
    expect(said(dialog)).to include("Public is full")
    expect(said(dialog)).not_to include("Needs approval")
    expect(dialog.at_css("button[type=submit]")).to be_nil
  end

  it "drops an empty one, and says in the button's place why another can't be" do
    web
    on_rail!(shop, "app-1", "protected")
    blog = railed_tenant!("blog", "public", "protected")
    ci = railed_tenant!("ci", "protected")
    rules_on_main!(ci, vms: { "ci-1" => { "host" => "ci-1.example.net", "rail" => "ci/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
                       rules: [ { "id" => "r000001", "from" => "tenant", "source" => "blog/public", "targets" => [ { "id" => "t000001", "vm" => "ci-1", "port" => "https" } ] } ])
    settings(shop)
    expect(ways).to eq("Protected" => "Move or retire app-1 and web-1 first", "Private" => "Drop")
    2.times { on_rail!(shop, "app-#{_1 + 2}", "protected") }
    settings(shop)
    expect(ways["Protected"]).to eq("Move or retire its 4 instances first")
    settings(blog)
    expect(ways).to eq("Public" => "Remove it from ci's rules first", "Protected" => "Drop")
    half = railed_tenant!("half", "public", "protected", ready: %w[protected])
    settings(half)
    expect(ways).to eq("Public" => "Drop", "Protected" => "It's the only rail that's ready")

    settings(shop, drop: "protected")
    expect(dialog).to be_nil
    settings(shop, drop: "private")
    expect(said(dialog)).to include("Drop shop's private rail?", "No instance is on it. Its network and its outbound rules are removed.", "Needs approval")
    post drop_tenant_rail_path("shop", "protected")
    expect(response).to have_http_status(:unprocessable_content)
    expect(said(dialog)).to include("Nothing was dropped. Move or retire its 4 instances first.")
    post drop_tenant_rail_path("shop", "public")
    expect(response).to redirect_to(tenant_path("shop", tab: "settings"))
  end

  it "takes nothing new from when its drop is asked for" do
    main_has!(shop)
    web
    post drop_tenant_rail_path("shop", "private")
    change = ChangeRequest.last
    expect(change).to have_attributes(tenant_step: "drop", tenant_rail: "shop/private")
    expect(response).to redirect_to(change_request_path(change))
    rail = shop.reload.rail_for("private")
    expect(VmRequest.rail_refusal(shop, rail)).to eq("is being dropped")
    app = Instance.create!(tenant: "legacy/fleet", name: "app-1", address: "module.app-1", in_git: true, in_state: true, network: "public", power_state: "on", observed_at: Time.current)
    expect(MoveRequest.new(instance: app, target: "shop/private").target_refusal).to eq("app-1 can't move onto shop's private rail: it is being dropped.")
    ci = railed_tenant!("ci", "protected")
    expect(TenantAccessRequest.new(tenant: ci, operation: "add_rule", params: { source: "tenant:shop/private", targets: [] }).tap(&:valid?).errors.full_messages.to_sentence).to include("isn't a ready tenant")
    expect(ExposeRequest.new(instance: web).refusal).to eq("Change ##{change.id} drops a rail of shop's: expose ports once it's done.")
    settings(shop)
    expect(ways["Private"]).to eq("Being dropped, change ##{change.id}")
    get tenants_path
    expect(said(page.at_css("#tenant_#{shop.id}"))).to match(/Dropping a rail|Waiting|Needs you|approval/i)
  end

  it "goes on with a drop that stopped, from the tenant's page and what needs him" do
    shop.write_rail!(shop.rail_for("private"), state: "deleting", unassigned_at: Time.current, interface_identifier: nil)
    web
    main_has!(shop)
    get root_path
    expect(said(page.at_css("main"))).to include("Finish dropping shop's private rail")
    get tenants_path
    expect(said(page.at_css("#tenant_#{shop.id}"))).to include("Finish dropping a rail")
    get tenant_path("shop")
    expect(said(page.at_css("#rail_private .act-line"))).to eq("The private rail is being dropped. It stopped. Protected works. Finish dropping it")
    settings(shop)
    expect(page.at_css("form[action='#{drop_tenant_rail_path("shop", "private")}']")).to be_present
    post unassigned_tenant_rail_path("shop", "private")
    expect(flash[:alert]).to include("isn't waiting for its interface")
    post drop_tenant_rail_path("shop", "private")
    expect(ChangeRequest.last).to have_attributes(tenant_step: "remove", title: "Finish dropping shop's private rail")
  end

  it "says what to do by hand when OPNsense refused to unassign it, and drops at once what main never had" do
    shop.write_rail!(shop.rail_for("private"), state: "deleting", note: "OPNsense refused the key")
    main_has!(shop, interfaces: false)
    get tenant_path("shop")
    expect(said(page.at_css("#rail_private"))).to include("OPNsense didn't unassign its interface.", "OPNsense refused the key")
    settings(shop)
    expect(ways["Private"]).to eq("Finish dropping it")
    post unassigned_tenant_rail_path("shop", "private")
    expect(Run.last.parameters).to eq("tenant" => "shop", "step" => "verify", "rail" => "private")
    Run.last.update_columns(state: "failed", failure_reason: "refused")
    post drop_tenant_rail_path("shop", "private")
    expect(Run.last.parameters).to eq("tenant" => "shop", "step" => "unassign", "rail" => "private")
    expect(response).to redirect_to(run_path(Run.last))
    settings(shop)
    expect(ways["Private"]).to eq("Being dropped")
    Run.last.update_columns(state: "failed", failure_reason: "refused")

    half = railed_tenant!("half", "public", "protected", ready: %w[protected])
    post drop_tenant_rail_path("half", "public")
    expect(flash[:notice]).to eq("half's public rail is dropped.")
    expect(half.reload.postures).to eq(%w[protected])
  end
end

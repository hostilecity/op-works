require "rails_helper"

# A tenant's Network tab (ACCESS-PORTS; mockups access-v4-tenant.html, access-v4-add-inbound.html, access-v4-edit-rule.html,
# access-v4-tenant-states.html): inbound rules read source → targets, each a VM's exposed port; outbound rules; and the
# drawers and dialogs, each change of the tenant's file opening a change or joining the open one.
RSpec.describe "Tenant access", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:shadetree) { new_tenant!("shadetree", posture: "protected", subnet: "10.27.192.0/28", interface_identifier: "opt9") }
  let!(:fleet) { new_tenant!("fleet", posture: "protected", subnet: "10.27.192.16/28", interface_identifier: "opt10") }
  let!(:stg) { placed_vm!("shadetree", "stg-shadetree") }
  let!(:prod) { placed_vm!("shadetree", "prod-shadetree") }
  let!(:lb) { legacy_vm!("lb") }
  let(:vms) do
    { "stg-shadetree" => { "host" => "stg-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } },
      "prod-shadetree" => { "host" => "prod-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } }
  end
  let(:lb_rule) { { "id" => "r000001", "from" => "instance", "source" => "lb", "source_host" => "lb.hostilecity.net", "source_network" => "protected", "reason" => "Cloudflare tunnel", "targets" => [ { "id" => "g7554d1", "vm" => "stg-shadetree", "port" => "https" } ] } }
  let(:fleet_rule) { { "id" => "r000002", "from" => "tenant", "source" => "fleet", "reason" => "Health checks", "targets" => [ { "id" => "t000001", "vm" => "stg-shadetree", "port" => "https" }, { "id" => "t000002", "vm" => "prod-shadetree", "port" => "https" } ] } }
  let(:egress) { [ { "id" => "e000001", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP", "reason" => "Error reporting" } ] }

  def page = Nokogiri::HTML(response.body)

  def rows(heading) = page.css("section[aria-labelledby=#{heading}] .tn").map { |row| row.css(".who, .ce, .sta, .why").map { _1.text.squish }.reject(&:empty?) }

  def tab(**query) = get(tenant_path("shadetree", tab: "access", **query))

  before do
    OpnsenseAlias.create!(name: "Sentry", alias_type: "host", seen_at: 1.minute.ago)
    exposed!(stg, "https")
    exposed!(stg, "postgres", "5432")
    exposed!(prod, "https")
  end

  it "lists inbound rules as source → targets, built-in rows last, and outbound rules that say what is an alias" do
    tenant_file!("shadetree", { "vms" => vms, "rules" => [ lb_rule, fleet_rule ], "egress" => egress })
    tab
    expect(response).to have_http_status(:ok)
    expect(rows("inbound_heading")).to eq([
      [ "lb legacy instance · protected /24", "to stg-shadetree · https 443/tcp", "Cloudflare tunnel", "Active" ],
      [ "Tenant fleet protected · 10.27.192.16/28", "to stg-shadetree · https 443/tcp prod-shadetree · https 443/tcp", "Health checks", "Active" ],
      [ "shadetree same tenant", "to Every instance all ports", "Built in" ],
      [ "Management network not read yet", "to Every instance · ssh 22/tcp", "Built in" ]
    ])
    expect(rows("outbound_heading").first).to eq([ "Sentry Alias", "on 443/tcp https", "Error reporting", "Active" ])
    expect(page.css("#rule-r000001 .mr a").map(&:text)).to eq([ "Edit", "Edit note", "Remove" ])
    expect(page.at_css("#add_inbound")["href"]).to eq(tenant_path("shadetree", tab: "access", drawer: "inbound"))
  end

  # VPN-NETWORK.
  it "offers the VPN among the networks once its interface is set, and shows its rule by that name" do
    networks = -> { page.css("#inbound_sources .pick-grp").last.css(".nm").map { _1.text.squish } }
    tab(drawer: "inbound")
    expect(networks.().join).not_to include("VPN")
    NetworkSetting.create!(management: {}, baseline: {}, vpn_interface: "opt20", read_at: Time.current)
    tab(drawer: "inbound")
    expect(networks.().last(2)).to eq([ "VPN every device on it", "Internet not for a protected tenant" ])
    expect(page.at_css("input[value='network:vpn']")["disabled"]).to be_nil
    rule = { "id" => "r000009", "from" => "network", "source" => "vpn", "targets" => [ { "id" => "t000009", "vm" => "stg-shadetree", "port" => "https" } ] }
    tenant_file!("shadetree", { "vms" => vms, "rules" => [ rule ] })
    tab(drawer: "inbound")
    expect(networks.()[-2]).to eq("VPN has a rule: edit it")
    expect(rows("inbound_heading").first).to eq([ "VPN every device on it", "to stg-shadetree · https 443/tcp", "Active" ])
    tab(drawer: "edit", rule: "r000009")
    expect(page.at_css("#edit_rule_drawer .fixed-src").text.squish).to eq("VPN every device on it")
    get tenant_path("shadetree")
    expect(page.css("#reached_by .pn2").map { [ _1.at_css("strong").text, _1.at_css(".pt2").text ] }).to eq([ %w[VPN 443] ])
    get instance_path(stg)
    expect(page.at_css("[aria-labelledby=network_heading]").text.squish).to include("VPN")
    private_tenant = new_tenant!("vault", posture: "private")
    get tenant_path(private_tenant.name, tab: "access", drawer: "inbound")
    expect(networks.()[-2]).to eq("VPN Private takes only protected tenants")
  end

  it "marks rules an open change adds, edits or removes, and a rule whose source was retired" do
    tenant_file!("shadetree", { "vms" => vms, "rules" => [ lb_rule, fleet_rule ], "egress" => egress })
    gone = legacy_vm!("sandbox")
    edited = lb_rule.merge("targets" => lb_rule["targets"] + [ { "id" => "t000009", "vm" => "prod-shadetree", "port" => "https" } ])
    runner = { "id" => "r000003", "from" => "network", "source" => "public", "targets" => [ { "id" => "t000003", "vm" => "stg-shadetree", "port" => "https" } ] }
    change = ChangeRequest.create!(root: "network", title: "Edit lb's rule in shadetree", kind: "access", state: "waiting_for_approval", pr_number: 74, head_sha: "b" * 40,
                                   files: [ { "tenant_access" => { "tenant" => "shadetree", "state" => { "tenant" => "shadetree", "vms" => vms, "rules" => [ edited, runner ], "egress" => [] } } } ],
                                   **ChangeRequest.requested_by(operator))
    tab
    expect(page.at_css("nav.tabs a[aria-current=page]").text.squish).to eq("Network, 1 needs you")
    expect(page.css(".ask").map { [ _1.text.squish, _1["href"] ] }).to eq([ [ "Approve a change Edit lb's rule in shadetree Review", change_request_path(change) ] ]) # the page's banner, once
    change.update!(failure: "Main changed since")
    tab
    expect(page.at_css(".ask[role=status]").text.squish).to eq("Change ##{change.id} is waiting for your approval Edit lb's rule in shadetree Main changed since Review")
    expect(rows("inbound_heading").first(4)).to eq([
      [ "lb legacy instance · protected /24", "to stg-shadetree · https 443/tcp prod-shadetree · https 443/tcp adding", "Cloudflare tunnel", "Editing Change ##{change.id}" ],
      [ "Tenant fleet protected · 10.27.192.16/28", "to stg-shadetree · https 443/tcp removing prod-shadetree · https 443/tcp removing", "Health checks", "Removing Change ##{change.id}" ],
      [ "Legacy public /24 10.28.0.0/24", "to stg-shadetree · https 443/tcp", "Pending Change ##{change.id}" ],
      [ "shadetree same tenant", "to Every instance all ports", "Built in" ]
    ])
    expect(rows("outbound_heading").first).to eq([ "Sentry Alias", "on 443/tcp https", "Error reporting", "Removing Change ##{change.id}" ])
    expect(page.css("#rule-r000002 .mr")).to be_empty # removing: no actions

    change.update!(state: "rejected")
    gone_rule = { "id" => "r000004", "from" => "instance", "source" => "sandbox", "source_host" => "sandbox.hostilecity.net", "source_network" => "protected", "targets" => [ { "id" => "t000004", "vm" => "prod-shadetree", "port" => "https" } ] }
    tenant_file!("shadetree", { "vms" => vms, "rules" => [ gone_rule ] })
    gone.update!(removed_at: Time.current)
    tab
    expect(rows("inbound_heading").first).to eq([ "sandbox retired Remove this rule", "to prod-shadetree · https 443/tcp", "Source gone" ])
    expect(page.at_css("#rule-r000004 .who a")["href"]).to eq(tenant_path("shadetree", tab: "access", drawer: "remove", rule: "r000004"))
  end

  # ACCESS_DUMPS=<folder> saves each page as it renders, for the pull request's pictures.
  it "has a row for every kind of rule, each in the colour and words of its state, what is built in last" do
    dump = ->(name) { File.write(File.join(ENV["ACCESS_DUMPS"], "#{name}.html"), response.body) if ENV["ACCESS_DUMPS"] }
    overview_tenant!("shop")
    { "payments" => "protected", "identity" => "private" }.each { |name, posture| overview_tenant!(name, posture:) }
    %w[web-1 web-2 db-1].each { |vm| overview_vm!(vm, "shop").then { exposed!(_1, "https") } }
    overview_vm!("ledger-db", "payments")
    port = ->(*ports, protocol: "TCP") { { "ports" => ports, "protocol" => protocol } }
    held = { "web-1" => { "host" => "web-1.example.net", "ports" => { "https" => port.("443"), "metrics" => port.("9100") } }, "web-2" => { "host" => "web-2.example.net", "ports" => { "https" => port.("443") } },
             "db-1" => { "host" => "db-1.example.net", "ports" => { "postgres" => port.("5432") } } }
    target = ->(id, vm, name, **more) { { "id" => id, "vm" => vm, "port" => name, **more.stringify_keys } }
    web = { "id" => "r000001", "from" => "internet", "reason" => "The shop", "targets" => [ target.("t000001", "web-1", "https", wan_port: 443) ] }
    health = { "id" => "r000002", "from" => "tenant", "source" => "identity", "reason" => "Health checks", "targets" => [ target.("t000002", "web-1", "metrics"), target.("t000003", "web-2", "https") ] }
    old = { "id" => "r000003", "from" => "instance", "source" => "build-old", "source_host" => "build-old.example.net", "source_network" => "protected", "targets" => [ target.("t000004", "db-1", "postgres") ] }
    out = [ { "id" => "e000001", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP", "reason" => "Error reports" }, { "id" => "e000002", "alias" => "Old_mail", "ports" => "587", "protocol" => "TCP", "reason" => "Order mail" } ]
    tenant_file!("shop", { "vms" => held, "rules" => [ web, health, old ], "egress" => out })
    tenant_file!("payments", { "vms" => { "ledger-db" => { "host" => "ledger-db.example.net", "ports" => { "postgres" => port.("5432") } } }, "rules" => [ { "id" => "r000009", "from" => "tenant", "source" => "shop", "targets" => [ target.("t000009", "ledger-db", "postgres") ] } ] })
    look = -> { page.css("section[aria-labelledby] .tn").map { |row| [ row.at_css("strong").text, row.at_css(".ico")["class"].split.last, row.at_css(".stt")["class"].split.last, row.at_css(".sta").text.squish ] } }
    get tenant_path("shop", tab: "access")
    dump.("access")
    expect(look.call).to eq([
      [ "Internet", "grn", "ok", "Active" ], [ "Tenant identity", "grn", "ok", "Active" ], [ "build-old", "red", "bad", "Source gone" ],
      [ "shop", "gry", "idle", "Built in" ], [ "Management network", "gry", "idle", "Built in" ],
      [ "Sentry", "grn", "ok", "Active" ], [ "Old_mail", "red", "bad", "Alias missing" ], [ "ledger-db", "grn", "ok", "Active" ],
      [ "OPNsense", "gry", "idle", "Built in" ], [ "Internet", "gry", "idle", "Built in" ]
    ])
    expect(page.css(".tn.built .mr")).to be_empty

    edited = health.merge("targets" => [ target.("t000003", "web-2", "https"), target.("t000005", "db-1", "postgres") ])
    added = { "id" => "r000004", "from" => "tenant", "source" => "payments", "reason" => "Refunds", "targets" => [ target.("t000006", "web-1", "https") ] }
    change = ChangeRequest.create!(root: "network", title: "Change shop's rules", kind: "access", state: "waiting_for_approval", pr_number: 74, head_sha: "b" * 40, **ChangeRequest.requested_by(operator),
                                   files: [ { "tenant_access" => { "tenant" => "shop", "state" => { "tenant" => "shop", "vms" => held, "rules" => [ web.merge("reason" => "The shop's site"), edited, added ], "egress" => out.first(1) } } } ])
    get tenant_path("shop", tab: "access")
    dump.("access-pending")
    expect(look.call.values_at(0, 1, 2, 3, 7)).to eq([ [ "Internet", "grn", "ok", "Active" ], [ "Tenant identity", "blu", "wait", "Editing Change ##{change.id}" ], [ "build-old", "gry", "wait", "Removing Change ##{change.id}" ],
                                                       [ "Tenant payments", "blu", "wait", "Pending Change ##{change.id}" ], [ "Old_mail", "gry", "wait", "Removing Change ##{change.id}" ] ])
    expect(page.css(".tn .sta a").pluck("href").uniq).to eq([ change_request_path(change) ])
    kinds = { { state: "proposing" } => "run", { state: "applying", approved_plan_hash: "f" * 64 } => "run", { state: "failed", failure: "No answer", approved_plan_hash: nil, approved_at: nil, replan_head_sha: "b" * 40 } => "warn" }
    kinds.each do |now, kind|
      change.update_columns(now)
      get tenant_path("shop", tab: "access")
      expect([ page.at_css(".ask[role=status]")["class"], page.at_css("#rule-r000004 .stt")&.[]("class") ]).to eq([ "ask #{kind}", "stt #{kind}" ]), now.to_s
      expect(page.at_css("#rule-r000004 .ico")["class"]).to eq(kind == "warn" ? "ico amb" : "ico blu")
    end
    get tenant_path("payments", tab: "access")
    dump.("access-none")
  end

  # Owner bug (2026-12-16): a note's edit opened or joined a change, but the note never showed. The file now holds the
  # note, so its change has something to write; the tab shows the note as pending while that change is open.
  it "shows an edited note as pending while its change is open, and as the note once it's applied" do
    tenant_file!("shadetree", { "vms" => vms, "rules" => [ lb_rule ], "egress" => egress })
    post change_tenant_access_path("shadetree"), params: { origin: "shadetree", tenant_access_request: { operation: "note", id: "r000001", reason: " Tunnel\band\n\tsmoke\f checks " } }
    change = ChangeRequest.order(:id).last
    expect(change.file_operations.sole.last.content).to include(%(note = "Tunneland smoke checks")) # control characters gone, a newline and tab one space
    change.update!(files: [ { "tenant_access" => { "tenant" => "shadetree", "state" => change.files.first.dig("tenant_access", "state").deep_merge("rules" => [ lb_rule.merge("reason" => "Tunnel and smoke checks") ]) } } ])
    change.update!(state: "waiting_for_approval", pr_number: 74, head_sha: "b" * 40)
    post change_tenant_access_path("shadetree"), params: { origin: "shadetree", tenant_access_request: { operation: "note", id: "e000001", reason: "Errors and traces" } }
    expect(response).to redirect_to(change_request_path(change)) # joined
    tab
    expect(rows("inbound_heading").first).to eq([ "lb legacy instance · protected /24", "to stg-shadetree · https 443/tcp", "Tunnel and smoke checks Pending, change ##{change.id}", "Active" ])
    expect(rows("outbound_heading").first).to eq([ "Sentry Alias", "on 443/tcp https", "Errors and traces Pending, change ##{change.id}", "Active" ])

    change.reload.update!(state: "applied", merge_sha: "f" * 40, merged_at: 1.minute.from_now)
    tab
    expect(rows("inbound_heading").first).to eq([ "lb legacy instance · protected /24", "to stg-shadetree · https 443/tcp", "Tunnel and smoke checks", "Active" ])
    expect(rows("outbound_heading").first).to eq([ "Sentry Alias", "on 443/tcp https", "Errors and traces", "Active" ])
  end

  # Owner, 2026-12-23: the button was off for a minute after each rule, while the change was being planned.
  it "goes on taking rules while the change is prepared, and once it couldn't be" do
    tenant_file!("shadetree", { "vms" => vms, "rules" => [ lb_rule ], "egress" => egress })
    post change_tenant_access_path("shadetree"), params: { origin: "shadetree", tenant_access_request: { operation: "unegress", id: "e000001" } }
    change = ChangeRequest.order(:id).last
    tab
    expect(page.at_css("#add_outbound")).to have_attributes(name: "a")
    expect(page.at_css("#add_outbound_refused")).to be_nil
    expect(page.at_css(".ask[role=status]").text.squish).to start_with("Change ##{change.id} is being checked")
    expect(page.css("#rule-r000001 .mr")).to be_present
    tab(drawer: "outbound")
    expect(page.at_css("#add_outbound_drawer button[type=submit]").text.squish).to eq("Add rule")
    post change_tenant_access_path("shadetree"), params: { origin: "shadetree", tenant_access_request: { operation: "note", id: "r000001", reason: "Tunnel" } }
    expect(response).to redirect_to(change_request_path(change))

    change.reload.failed!(from: "proposing", message: "git clone exited with status 128")
    tab
    expect(page.at_css(".ask[role=status]").text.squish).to start_with("Change ##{change.id} couldn't be checked").and include("git clone exited with status 128")
    expect(page.at_css("#add_outbound")).to have_attributes(name: "a")
    get change_request_path(change)
    expect(page.css("#change_notice button").map(&:text)).to eq([ "Try again", "Reject" ])
    post plan_again_change_request_path(change)
    expect(flash[:notice]).to eq("Checking it again. It needs your approval once it is ready.")
  end

  it "says why there's no rule yet: nothing exposed, or no rules" do
    PortExposure.delete_all
    tab
    expect(page.at_css("#add_inbound").name).to eq("button")
    expect(page.at_css("#add_inbound")).to have_attributes(name: "button")
    expect(page.at_css("#add_inbound")["aria-describedby"]).to eq("nothing_exposed_why")
    expect(page.at_css("#add_inbound_refused")).to be_nil
    expect(page.at_css("#nothing_exposed_why").text.squish).to eq("Expose a port on prod-shadetree or stg-shadetree first.")
    expect(page.at_css(".blank").text.squish).to eq("No exposed ports Expose a port on prod-shadetree or stg-shadetree first.")
    exposed!(stg, "https")
    tab
    expect(page.at_css(".blank").text.squish).to eq("No inbound rules")
    expect(page.at_css("#add_outbound")["href"]).to eq(tenant_path("shadetree", tab: "access", drawer: "outbound"))
  end

  it "adds a rule from the drawer: a source and the ports picked, refusing a source that has a rule" do
    tenant_file!("shadetree", { "vms" => vms, "rules" => [ lb_rule ] })
    tab(drawer: "inbound")
    drawer = page.at_css("#add_inbound_drawer")
    expect(drawer.css(".pick-grp h3").map(&:text)).to eq([ "Tenants", "Instances on a legacy /24", "Networks" ])
    expect(drawer.css("label.pick-opt").map { _1.text.squish }).to include("fleet protected · 10.27.192.16/28", "shadetree same tenant", "lb has a rule: edit it", "Internet not for a protected tenant")
    expect(drawer.css("label.pick-opt a").sole["href"]).to eq(tenant_path("shadetree", tab: "access", drawer: "edit", rule: "r000001"))
    expect(drawer.css("input[name='tenant_access_request[targets][]']").map { _1["value"] }).to eq(%w[prod-shadetree/https stg-shadetree/https stg-shadetree/postgres])
    expect(drawer.at_css(".plan-box .ph")).to be_nil # it joins no open change

    post change_tenant_access_path("shadetree"), params: { origin: "shadetree", tenant_access_request: { operation: "add_rule", source: "tenant:fleet", targets: [ "stg-shadetree/postgres" ], reason: "db" } }
    change = ChangeRequest.order(:id).last
    expect(response).to redirect_to(change_request_path(change))
    expect(change.files.first.dig("tenant_access", "state", "rules").last).to include("source" => "fleet", "reason" => "db")

    change.update!(state: "rejected")
    post change_tenant_access_path("shadetree"), params: { origin: "shadetree", drawer: "inbound", tenant_access_request: { operation: "add_rule", source: "instance:lb", targets: [ "prod-shadetree/https" ] } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#add_inbound_drawer [role=alert]").text.squish).to eq("Nothing was opened. Lb has a rule already: edit it")
    expect(page.at_css("#add_inbound_drawer input[value='prod-shadetree/https'][checked]")).to be_present
  end

  it "edits a rule: current targets ticked, and Remove rule; removes one from its dialog; edits a note" do
    tenant_file!("shadetree", { "vms" => vms, "rules" => [ lb_rule ], "egress" => egress })
    tab(drawer: "edit", rule: "r000001")
    drawer = page.at_css("#edit_rule_drawer")
    expect(drawer.at_css("h2").text).to eq("Edit lb's rule")
    expect(drawer.css("input[type=checkbox][checked]").map { _1["value"] }).to eq([ "stg-shadetree/https" ])
    expect(drawer.css(".drawer-foot a, .drawer-foot button").map { _1.text.squish }).to eq([ "Remove rule", "Cancel", "Save" ])
    post change_tenant_access_path("shadetree"), params: { origin: "shadetree", tenant_access_request: { operation: "edit_rule", id: "r000001", targets: [ "stg-shadetree/https", "prod-shadetree/https" ] } }
    expect(ChangeRequest.order(:id).last.files.first.dig("tenant_access", "state", "rules").sole["targets"].size).to eq(2)
    ChangeRequest.order(:id).last.update!(state: "rejected")

    tab(drawer: "remove", rule: "r000001")
    dialog = page.at_css("#remove_rule_dialog")
    expect(dialog.at_css("h2").text).to eq("Remove lb's rule?")
    expect(dialog.at_css(".plan-box li").text.squish).to eq("− Remove rule lb → stg-shadetree · https")
    expect(dialog.at_css("button[type=submit]").text).to eq("Remove")

    tab(drawer: "note", rule: "e000001")
    expect(page.at_css("#edit_note_drawer input[name='tenant_access_request[reason]']")["value"]).to eq("Error reporting")
    tab(drawer: "note", rule: "r000009")
    expect(page.at_css("#edit_note_drawer")).to be_nil
    tab(drawer: "edit", rule: "r000009")
    expect(page.at_css("#edit_rule_drawer")).to be_nil
    tab(drawer: "remove", rule: "r000009")
    expect(page.at_css("#remove_rule_dialog")).to be_nil
  end

  it "adds an outbound rule to an alias, or to another tenant's VM port as that tenant's rule from this one" do
    api = placed_vm!("fleet", "fleet-api")
    exposed!(api, "https")
    tab(drawer: "outbound")
    drawer = page.at_css("#add_outbound_drawer")
    expect(drawer.css("label.pick-opt").map { _1.text.squish }).to eq([ "Sentry Host", "fleet-api · https 443/tcp · tenant fleet" ])
    post change_tenant_access_path("shadetree"), params: { origin: "shadetree", tenant_access_request: { operation: "outbound", aliases: [ "Sentry" ], ports: "443", protocol: "TCP" } }
    expect(ChangeRequest.order(:id).last).to have_attributes(target_path: "tf-config/projects/network/access_tenant_shadetree.tf", title: "Allow shadetree out to Sentry")
    post change_tenant_access_path("shadetree"), params: { origin: "shadetree", tenant_access_request: { operation: "outbound", destination: "port:fleet:fleet-api/https", reason: "webhooks" } }
    change = ChangeRequest.order(:id).last
    expect(change).to have_attributes(target_path: "tf-config/projects/network/access_tenant_fleet.tf", title: "Allow tenant shadetree to fleet-api https in fleet")
    change.update!(state: "applied", merge_sha: "f" * 40, merged_at: Time.current)
    ChangeRequest.where(target_path: "tf-config/projects/network/access_tenant_shadetree.tf").update_all(state: "rejected")

    tab
    expect(rows("outbound_heading").first).to eq([ "fleet-api instance in tenant fleet · fleet's rule", "on 443/tcp https", "webhooks", "Active" ])
    expect(page.at_css(".tn.c-ro .who a")["href"]).to eq(tenant_path("fleet", tab: "access", anchor: "rule-#{change.files.first.dig('tenant_access', 'state', 'rules').sole['id']}"))
    tab(drawer: "outbound")
    expect(page.css("#add_outbound_drawer label.pick-opt").map { _1.text.squish }.last).to eq("fleet-api · https reached already")
    form = page.css(".tn.c-ro form").first
    post form["action"], params: Rack::Utils.parse_nested_query(form.css("input").map { "#{CGI.escape(_1['name'])}=#{CGI.escape(_1['value'].to_s)}" }.join("&"))
    expect(ChangeRequest.order(:id).last).to have_attributes(target_path: "tf-config/projects/network/access_tenant_fleet.tf", title: "Remove tenant shadetree's rule in fleet")
  end

  it "adds a rule for each alias in one change, with its description from the last sync as its note, whatever is sent" do
    OpnsenseAlias.find_by!(name: "Sentry").update!(description: %(Error "reports"\n<b>& traces</b>))
    OpnsenseAlias.create!(name: "Zone", alias_type: "host", seen_at: 1.minute.ago)
    tab(drawer: "outbound")
    drawer = page.at_css("#add_outbound_drawer")
    # The list without script; no note to send, but for an exposed port.
    expect(drawer.css("input[type=checkbox]").map { [ _1["name"], _1["value"] ] }).to eq([ [ "tenant_access_request[aliases][]", "Sentry" ], [ "tenant_access_request[aliases][]", "Zone" ] ])
    expect(drawer.css("b").map(&:text)).not_to include("& traces")
    expect(drawer.at_css("[data-kind=port] #tenant_access_request_reason").ancestors("[hidden]")).to be_present

    post change_tenant_access_path("shadetree"), params: { origin: "shadetree", destination_type: "alias", tenant_access_request: { operation: "outbound", aliases: %w[Sentry Zone], ports: "443", protocol: "TCP", reason: "mine" } }
    change = ChangeRequest.sole
    expect(change.title).to eq("Allow shadetree out to Sentry and Zone")
    egress = change.files.first.dig("tenant_access", "state", "egress")
    expect(egress.map { _1.except("id") }).to eq([ { "alias" => "Sentry", "ports" => "443", "protocol" => "TCP", "reason" => %(Error "reports" <b>& traces</b>) }, { "alias" => "Zone", "ports" => "443", "protocol" => "TCP" } ])
    expect(egress.map { _1["id"] }.uniq.size).to eq(2)
  end

  it "goes by the destination type picked, whatever is still selected under the other one" do
    exposed!(placed_vm!("fleet", "fleet-api"), "https")
    send_outbound = lambda do |type, **values|
      post change_tenant_access_path("shadetree"), params: { origin: "shadetree", drawer: "outbound", destination_type: type, tenant_access_request: { operation: "outbound", ports: "443", protocol: "TCP", **values } }
    end
    both = { aliases: [ "Sentry" ], destination: "port:fleet:fleet-api/https" }
    send_outbound.("alias", **both)
    expect(ChangeRequest.sole.title).to eq("Allow shadetree out to Sentry")
    send_outbound.("port", **both)
    expect(ChangeRequest.order(:id).last.title).to eq("Allow tenant shadetree to fleet-api https in fleet")

    expect { send_outbound.("port", aliases: [ "Sentry" ]) }.not_to change(ChangeRequest, :count)
    expect(page.at_css("#add_outbound_drawer [role=alert]").text.squish).to eq("Nothing was opened. Choose an instance's exposed port")
    expect(page.at_css("#outbound_type_port")["checked"]).to be_present
    send_outbound.("alias", destination: "port:fleet:fleet-api/https")
    expect(page.at_css("#add_outbound_drawer [role=alert]").text.squish).to eq("Nothing was opened. Choose at least one alias")
    expect(page.at_css("#outbound_type_alias")["checked"]).to be_present
  end

  it "adds none when one is refused, names it, and keeps what was chosen" do
    OpnsenseAlias.create!(name: "Zone", alias_type: "host", seen_at: 1.minute.ago)
    expect do
      post change_tenant_access_path("shadetree"), params: { origin: "shadetree", drawer: "outbound", destination_type: "alias", tenant_access_request: { operation: "outbound", aliases: %w[Sentry Zone Gone], ports: "22", protocol: "TCP" } }
    end.not_to change(ChangeRequest, :count)
    drawer = page.at_css("#add_outbound_drawer")
    expect(drawer.at_css("[role=alert]").text.squish).to eq("Nothing was opened. Gone isn't an alias OPNsense listed at the last sync: make it in OPNsense, then Sync now")
    expect(drawer.css("input[type=checkbox][checked]").map { _1["value"] }).to eq(%w[Sentry Zone])
    expect(drawer.at_css("#tenant_access_request_ports")["value"]).to eq("22")
  end

  it "removes another tenant's whole rule from this one when its last target goes, from the outbound Remove" do
    api = placed_vm!("fleet", "fleet-api")
    exposed!(api, "https")
    tenant_file!("fleet", { "vms" => { "fleet-api" => { "host" => "fleet-api-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
                            "rules" => [ { "id" => "r000009", "from" => "tenant", "source" => "shadetree", "targets" => [ { "id" => "t000009", "vm" => "fleet-api", "port" => "https" } ] } ] })
    tab
    form = page.css(".tn.c-ro form").first
    expect(form["action"]).to eq(change_tenant_access_path("fleet"))
    post form["action"], params: Rack::Utils.parse_nested_query(form.css("input").map { "#{CGI.escape(_1['name'])}=#{CGI.escape(_1['value'].to_s)}" }.join("&"))
    change = ChangeRequest.order(:id).last
    expect(change).to have_attributes(target_path: "tf-config/projects/network/access_tenant_fleet.tf", title: "Remove tenant shadetree's rule in fleet",
                                      files: [ { "delete" => "tf-config/projects/network/access_tenant_fleet.tf" } ])
  end

  it "refuses an outbound rule elsewhere on the page it came from, and knows no other tenant" do
    post change_tenant_access_path("shadetree"), params: { origin: "shadetree", drawer: "outbound", tenant_access_request: { operation: "outbound", destination: "port:nobody:x/y" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#add_outbound_drawer [role=alert]").text.squish).to start_with("Nothing was opened.")
    post change_tenant_access_path("shadetree"), params: { tenant_access_request: { operation: "note", id: "r000009" } }
    expect(page.at_css("[role=alert]").text.squish).to eq("Nothing was opened. That rule isn't there any more")
    post change_tenant_access_path("nobody"), params: { tenant_access_request: { operation: "note" } }
    expect(response).to have_http_status(:not_found)
  end

  it "shows a tenant's VMs' own files as the migration would write them, and opens the migration" do
    vm_file!("stg-shadetree", { "network" => "tenant", "tenant" => "shadetree", "host" => "stg-shadetree-vm.hostilecity.net", "exposures" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } },
                                "grants" => [ { "id" => "g7554d1", "exposure" => "https", "from" => "instance", "source" => "lb", "source_host" => "lb.hostilecity.net", "source_network" => "protected", "reason" => "tunnel" } ],
                                "egress" => egress })
    tab
    expect(page.at_css("#migration").text.squish).to start_with("These rules are still in stg-shadetree's own access file.")
    expect(rows("inbound_heading").first).to eq([ "lb legacy instance · protected /24", "to stg-shadetree · https 443/tcp", "tunnel", "Active" ])
    expect(page.at_css("#add_inbound")["disabled"]).to be_present
    expect(page.css("#rule-r7554d1 .mr")).to be_empty
    post migrate_tenant_access_path("shadetree")
    change = ChangeRequest.order(:id).last
    expect(change.kind).to eq("access_migrate")
    expect(response).to redirect_to(change_request_path(change))
    tab
    expect(page.at_css("#migration").text.squish).to include("Change ##{change.id} for shadetree's rules is still open: finish it first.")
    post migrate_tenant_access_path("shadetree")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("[role=alert]").text.squish).to eq("Nothing was opened. Change ##{change.id} for shadetree's rules is still open: finish it first.")
  end

  it "is read-only for a legacy tenant, its VMs' own files read as rules" do
    vm_file!("lb", { "network" => "protected", "host" => "lb.hostilecity.net", "exposures" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } },
                     "grants" => [ { "id" => "g000005", "exposure" => "https", "from" => "network", "source" => "public", "reason" => "tunnel" } ], "egress" => [] })
    get legacy_tenant_path("platform", tab: "access")
    expect(page.at_css("#read_only").text.squish).to eq("platform is a legacy tenant: read-only.")
    expect(rows("inbound_heading")).to eq([ [ "Legacy public /24 10.28.0.0/24", "to lb · https 443/tcp", "tunnel", "Active" ] ])
    expect(page.css("#add_inbound, #add_outbound, .tn .mr")).to be_empty
    expect(page.at_css("section[aria-labelledby=outbound_heading] .blank").text).to eq("No outbound rules")
    get legacy_tenant_path("platform", tab: "access", drawer: "inbound")
    expect(page.at_css("#add_inbound_drawer")).to be_nil
  end

  it "says that the last read of OPNsense's aliases failed, why, and where to see it, until one succeeds" do
    sync = ->(state) { Run.create!(job_type: "alias_sync", parameters: {}, state:, failure_reason: ("error" if state == "failed"), finished_at: 5.minutes.ago, **Run.starter_columns(Audit::SYSTEM)) }
    get tenant_path("shadetree", tab: "access")
    expect(page.at_css("#alias_sync_failed")).to be_nil
    failed = sync.("failed")
    get tenant_path("shadetree", tab: "access")
    expect(page.at_css("#alias_sync_failed").text.squish).to start_with("Reading OPNsense's aliases failed 5 minutes ago: ")
    RunLog.new(failed).console("Failed: OPNsense refused the console's key (HTTP 403)")
    Run.create!(job_type: "alias_sync", parameters: {}, state: "running", heartbeat_at: Time.current, **Run.starter_columns(Audit::SYSTEM)) # not known yet
    get tenant_path("shadetree", tab: "access")
    expect(page.at_css("#alias_sync_failed").text.squish).to eq("Reading OPNsense's aliases failed 5 minutes ago: OPNsense refused the console's key (HTTP 403). See the run")
    expect(page.at_css("#alias_sync_failed a")["href"]).to eq(run_path(failed))
    Run.where(state: "running").delete_all
    get root_path # the Overview and the bell say the same
    expect(page.at_css(".you").text.squish).to include("OPNsense refused the console's key (HTTP 403)")
    expect(page.css(".bell-item").map { _1.text.squish }).to include(a_string_including("OPNsense refused the console's key (HTTP 403), "))
    RunLog.new(failed).console("Failed: fw.example.net's certificate (SHA-256 #{"ab" * 32}) isn't the pinned one: nothing was sent")
    expect(OpnsenseAlias.why_failed(failed)).to eq("fw.example.net's certificate isn't the pinned one: nothing was sent")
    sync.("succeeded")
    get tenant_path("shadetree", tab: "access")
    expect(page.at_css("#alias_sync_failed")).to be_nil
  end

  it "reads OPNsense's aliases again from the tab, once OPNsense is set up" do
    post sync_aliases_path, params: { tenant_key: "shadetree" }
    expect(response).to redirect_to(tenant_path("shadetree", tab: "access"))
    expect(flash[:alert]).to eq("Set up OPNsense in Settings, Integrations first.")
    Integration.transaction { Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator) }
    post sync_aliases_path
    expect(response).to redirect_to(instances_path)
    expect(Run.where(job_type: "alias_sync").sole).to have_attributes(state: "queued", started_by_id: operator.id)
    get tenant_path("shadetree", tab: "access")
    sync = page.at_css("form[action^='#{sync_aliases_path}'] button")
    expect([ sync.text, sync.key?("disabled"), sync["aria-busy"] ]).to eq([ "Syncing…", true, "true" ])
    expect { post sync_aliases_path }.not_to change(Run, :count)
    Run.last.update!(state: "succeeded", finished_at: Time.current)
    get tenant_path("shadetree", tab: "access")
    expect(page.at_css("form[action^='#{sync_aliases_path}'] button").text).to eq("Sync now")
  end
end

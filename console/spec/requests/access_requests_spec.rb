require "rails_helper"

# An instance's Access tab (ACCESS-POLICIES, FR-6.2, FR-6.3, FR-6.5; ACCESS-V3, mockups access-v3.html,
# access-v3-add-inbound.html, access-v3-add-outbound.html, access-v3-states.html): its posture, the open change, its
# inbound and outbound rules with the built-in rows, each warning's fix, and the drawers that add a rule.
RSpec.describe "Instance access", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:shadetree) { new_tenant!("shadetree", posture: "protected", subnet: "10.27.192.0/28", interface_identifier: "opt9") }
  let!(:fleet_tenant) { new_tenant!("fleet", posture: "protected", subnet: "10.27.192.16/28", interface_identifier: "opt10") }
  let!(:stg) do
    Instance.create!(tenant: "legacy/shadetree", name: "stg-shadetree", address: "module.stg-shadetree", in_git: true, in_state: true, network: "tenant",
                     dns_name: "stg-shadetree-vm.hostilecity.net", ipv4: "10.27.192.2")
  end
  let!(:lb) { Instance.create!(tenant: "legacy/platform", name: "lb", address: "module.lb", in_git: true, in_state: true, network: "protected", dns_name: "lb-vm.hostilecity.net", ipv4: "10.27.0.10") }
  let!(:fleet) { Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, dns_name: "fleet-vm.hostilecity.net") }

  def page = Nokogiri::HTML(response.body)

  def rows(heading) = page.css("section[aria-labelledby=#{heading}] tbody tr").map { |tr| tr.css("td").first(4).map { _1.text.squish } }

  def access(name, state, **attributes)
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "c" * 40, merged_at: Time.current,
                          files: [ { "access" => { "name" => name, "state" => state } } ], **ChangeRequest.requested_by(operator), **attributes)
  end

  def open_change(name, state, title: "Allow lb on 443/tcp into stg-shadetree")
    ChangeRequest.create!(root: "network", title:, kind: "access", state: "waiting_for_approval", pr_number: 71, head_sha: "b" * 40, base_sha: "a" * 40,
                          files: [ { "access" => { "name" => name, "state" => state } } ], **ChangeRequest.requested_by(operator))
  end

  def stg_state(**more) = { "network" => "tenant", "tenant" => "shadetree", "host" => "stg-shadetree-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => [] }.merge(more.stringify_keys)

  def https = { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } }

  def from_lb(id = "g000001") = { "id" => id, "exposure" => "https", "from" => "instance", "source" => "lb", "source_host" => "lb-vm.hostilecity.net", "source_network" => "protected", "reason" => "Cloudflare tunnel" }

  let(:egress) { [ { "id" => "e000001", "alias" => "fastly_public", "ports" => "443", "protocol" => "TCP", "reason" => "rubygems" } ] }

  before do
    NetworkSetting.create!(management: { "legacy_protected" => { "interface" => "lan", "net" => "10.27.0.0/24" } }, baseline: {}, read_at: Time.current)
    OpnsenseAlias.create!(name: "fastly_public", alias_type: "urltable", description: "Fastly public IPs", seen_at: 4.minutes.ago)
    OpnsenseAlias.create!(name: "ses_smtp", alias_type: "host", seen_at: 4.minutes.ago)
  end

  it "lists a tenant VM's rules, the pending one first, then the built-in rows from the network project's settings" do
    access("stg-shadetree", stg_state(egress:))
    change = open_change("stg-shadetree", stg_state(egress:, exposures: https, grants: [ from_lb ]))
    get instance_path(stg, tab: "access")
    expect(page.at_css("nav.tab-bar a[aria-current=page]").text.squish).to eq("Access1 (1 pending)")
    expect(page.at_css(".posture-strip")).to be_nil # removed from both Access tabs (owner, 2026-12-16)
    expect(page.at_css(".pend-bar").text.squish).to eq("Change ##{change.id} is waiting for your approval: allow lb on 443/tcp into stg-shadetree. Review")
    expect(rows("inbound_heading")).to eq([ [ "443/tcphttps", "lb legacy protected", "Cloudflare tunnel", "Pending ##{change.id}" ],
                                            [ "Anyall ports", "shadetree same tenant", "VMs in one tenant reach each other", "Built in" ],
                                            [ "22/tcpssh", "Legacy protected /24 10.27.0.0/24", "Management network: SSH for services, backups and deploys", "Built in" ] ])
    # Protected: no web out built in (ADR 0024); the last row says outbound is by rule only.
    expect(rows("outbound_heading").map(&:first)).to eq([ "443/tcphttps", "53, 123, 4460dns, ntp, nts-ke", "Anyall ports", "Anyall ports" ])
    expect(rows("outbound_heading").last).to eq([ "Anyall ports", "Anything else blocked", "Every other destination, the internet included: protected reaches out by rule only", "Built in" ])
    expect(page.at_css("section[aria-labelledby=outbound_heading] .sub").text).to eq("What every VM in tenant shadetree can reach · kept in stg-shadetree's access file")
    expect(rows("outbound_heading").first).to eq([ "443/tcphttps", "fastly_public OPNsense alias · URL table", "rubygems", "Active" ])
    expect(page.css("button.row-menu-button").map { _1["aria-label"] }).to eq([ "Actions for 443/tcp lb", "Actions for 443/tcp fastly_public" ])
    expect(page.css("button.row-menu-button").map { _1["id"] }.uniq.size).to eq(2)
    expect(page.at_css("#add_inbound")).to have_attributes(name: "a", text: "Add inbound rule")
    expect(page.text).to include("Aliases synced from OPNsense 4 minutes ago")
  end

  it "says Nobody yet for a port nobody may reach, and shows a removal struck through" do
    access("stg-shadetree", stg_state(exposures: https.merge("web" => { "ports" => [ "80" ], "protocol" => "TCP" }), grants: [ from_lb ], egress:))
    change = open_change("stg-shadetree", stg_state(exposures: https.merge("web" => { "ports" => [ "80" ], "protocol" => "TCP" }, "pg" => { "ports" => [ "5432" ], "protocol" => "TCP" })),
                         title: "Remove a rule into stg-shadetree")
    get instance_path(stg, tab: "access")
    expect(rows("inbound_heading").first(4)).to eq([ [ "5432/tcppg", "Nobody yet exposed, no one allowed", "", "Pending ##{change.id}" ],
                                                     [ "80/tcpweb", "Nobody yet exposed, no one allowed", "", "Active" ],
                                                     [ "443/tcphttps", "lb legacy protected", "Cloudflare tunnel", "Removing ##{change.id}" ],
                                                     [ "Anyall ports", "shadetree same tenant", "VMs in one tenant reach each other", "Built in" ] ])
    expect(page.css("section[aria-labelledby=inbound_heading] tr.removing")).to be_one
    expect(page.at_css("tr.removing .row-menu-button")).to be_nil # nothing to do on a rule leaving
    expect(rows("outbound_heading").first).to eq([ "443/tcphttps", "fastly_public OPNsense alias · URL table", "rubygems", "Removing ##{change.id}" ])
  end

  it "shows empty lists with quick buttons, and the drawer filled in for each" do
    get instance_path(stg, tab: "access")
    expect(page.css(".rules-empty h3").map(&:text)).to eq([ "No inbound rules", "No outbound rules" ])
    expect(page.css(".rules-empty a").map(&:text).map(&:squish)).to eq([ "Allow HTTPS 443", "Allow SSH 22", "Allow Postgres 5432", "Custom rule", "Add outbound rule" ])
    expect(page.at_css("section[aria-labelledby=outbound_heading] .rules-empty p").text)
      .to eq("Every VM in shadetree reaches DNS and time only. Protected tenants reach the internet by rule only: add one per destination.")
    get instance_path(stg, tab: "access", add: "inbound", preset: "postgres")
    drawer = page.at_css("dialog#add_inbound_drawer")
    expect(drawer["aria-labelledby"]).to eq("add_inbound_drawer_title")
    expect(drawer.at_css("#add_inbound_drawer_sub").text).to eq("To stg-shadetree, in tenant shadetree (protected)")
    expect(drawer.at_css("#inbound_preset_postgres")["checked"]).to eq("checked")
    expect(drawer.css("input#access_request_name, input#access_request_ports").map { _1["value"] }).to eq(%w[postgres 5432])
    expect(drawer.css(".pick-grp").map { [ _1.at_css("h3").text, _1.css(".pick-opt").map { |o| o.at_css(".nm").text.squish } ] }).to eq([
      [ "Tenants", [ "fleet Protected · 0 VMs", "shadetree Same tenant: already allowed." ] ],
      [ "VMs on a legacy /24", [ "fleet Legacy /24 not known", "lb Legacy protected" ] ],
      [ "Legacy /24s", [ "Public /24 Every VM on it", "Protected /24 Every VM on it", "Private /24 Every VM on it" ] ],
      [ "Internet", [ "Internet (port forward) Protected never takes internet traffic. Use the Cloudflare tunnel on lb." ] ]
    ])
    expect(drawer.css("input[type=radio][disabled]").map { _1["value"] }).to eq([ "tenant:shadetree", "internet:" ])
    expect(drawer.css("[role=group]").map { _1["aria-labelledby"] }).to all(start_with("inbound_grp_"))
    expect(drawer.css("[id]").map { _1["id"] }.tally.values).to all(eq(1))
    expect(drawer.at_css(".plan-box").text.squish).to eq("tf-config/projects/network/access_stg-shadetree.tf · new change + Expose postgres 5432/tcp on stg-shadetree Not exposed yet, so this rule exposes it " \
                                                         "+ Allow the source you choose → stg-shadetree on 5432/tcp A pass rule on the source's OPNsense interface")
    expect(drawer.at_css(".drawer-foot button[type=submit]").text).to eq("Open change")
    expect(drawer.css("a[data-action='drawer#close']").map { _1["href"] }.uniq).to eq([ instance_path(stg, tab: "access") ])
  end

  it "adds an inbound rule: one change that exposes the port and allows the source" do
    post change_access_instance_path(stg), params: { add: "inbound", origin: "instance:#{stg.id}",
                                                     access_request: { operation: "add_inbound", name: "https", ports: "443", protocol: "TCP", source_choice: "instance:lb", reason: "Cloudflare tunnel" } }
    change = ChangeRequest.last
    expect(response).to redirect_to(change_request_path(change))
    expect(change).to have_attributes(title: "Allow instance lb on 443/tcp into stg-shadetree", kind: "access")
    state = change.files.first.dig("access", "state")
    expect(state).to include("exposures" => https, "grants" => [ include("exposure" => "https", "from" => "instance", "source" => "lb", "source_network" => "protected") ])

    post change_access_instance_path(stg), params: { add: "inbound", origin: "instance:#{stg.id}",
                                                     access_request: { operation: "add_inbound", name: "ssh", ports: "22", protocol: "TCP", source_choice: "internet:", wan_port: "2222" } }
    expect(response).to have_http_status(:unprocessable_content)
    drawer = page.at_css("dialog#add_inbound_drawer")
    expect(drawer.at_css(".notice-alert").text).to include("Nothing was opened. Change ##{change.id} for stg-shadetree's access is being planned")
    expect(drawer.css("input#access_request_name, input#access_request_ports").map { _1["value"] }).to eq(%w[ssh 22]) # as sent
    expect(page.at_css("button#add_inbound[disabled]")).to be_present
    expect(page.at_css("#add_inbound_refused").text).to include("is being planned")
  end

  it "joins the open change: the drawer and its button say so, and a refused grant leaves the file as it was" do
    access("stg-shadetree", stg_state(egress:))
    change = open_change("stg-shadetree", stg_state(egress:, exposures: https, grants: [ from_lb ]))
    get instance_path(stg, tab: "access", add: "inbound", preset: "https")
    drawer = page.at_css("dialog#add_inbound_drawer")
    expect(drawer.at_css("#inbound_preset_https").parent.at_css(".ex").text).to eq("exposed")
    expect(drawer.at_css("input#access_request_name")["value"]).to eq("https")
    expect(drawer.at_css(".plan-box .ph").text.squish).to eq("tf-config/projects/network/access_stg-shadetree.tf · joins change ##{change.id}, waiting for approval")
    expect(drawer.at_css(".plan-box li.mod").text.squish).to eq("= Already in ##{change.id}: allow lb on 443/tcp into stg-shadetree Unchanged")
    expect(drawer.at_css(".drawer-foot").text.squish).to eq("Adds to change ##{change.id}. Nothing changes until you approve it. Cancel Add to change ##{change.id}")
    change.update_columns(failure: "Allow x wasn't added: the plan failed. The change waits for approval as it was.") # a join that pushed nothing
    get instance_path(stg, tab: "access")
    expect(page.at_css(".pend-bar").text).to include("Allow x wasn't added: the plan failed.")

    post change_access_instance_path(stg), params: { add: "inbound", origin: "instance:#{stg.id}", access_request: { operation: "add_inbound", name: "https", ports: "443", protocol: "TCP", source_choice: "instance:lb" } }
    expect(page.at_css("dialog .notice-alert").text).to include("That source may reach https already")
    expect(change.reload.state).to eq("waiting_for_approval")

    post change_access_instance_path(stg), params: { add: "inbound", origin: "instance:#{stg.id}", access_request: { operation: "add_inbound", name: "pg", ports: "5432", protocol: "TCP", source_choice: "tenant:fleet" } }
    expect(response).to redirect_to(change_request_path(change))
    expect(change.reload).to have_attributes(state: "proposing", title: "Allow lb on 443/tcp into stg-shadetree; allow tenant fleet on 5432/tcp into stg-shadetree")
    expect(flash[:notice]).to eq("Changing stg-shadetree's access. The worker is opening the pull request and planning the network project.")
  end

  it "adds an outbound rule to an alias, or to another VM's exposed port in that VM's file, and edits a note" do
    access("lb", { "network" => "protected", "host" => "lb-vm.hostilecity.net", "exposures" => https, "grants" => [], "egress" => [] })
    access("stg-shadetree", stg_state(egress:))
    get instance_path(stg, tab: "access", add: "outbound")
    drawer = page.at_css("dialog#add_outbound_drawer")
    expect(drawer.at_css("#add_outbound_drawer_sub").text).to eq("From tenant shadetree (protected), for all its VMs")
    expect(drawer.css("[data-kind=alias] .pick-opt").map { [ _1.at_css(".nm").text.squish, _1.at_css(".meta").text ] })
      .to eq([ [ "fastly_public URL table · Fastly public IPs", "443 allowed" ], [ "ses_smtp Host", "" ] ])
    expect(drawer.css("[data-kind=port] .pick-opt .nm").map { _1.text.squish }).to eq([ "lb · https 443/tcp · platform (Legacy) Legacy" ])
    expect(drawer.at_css("[data-kind=port]").key?("hidden")).to be(true)

    post change_access_instance_path(stg), params: { add: "outbound", origin: "instance:#{stg.id}", access_request: { operation: "outbound", destination: "alias:ses_smtp", ports: "587", protocol: "TCP", reason: "Mailer" } }
    egress_change = ChangeRequest.last
    expect(egress_change.files.first.dig("access", "state", "egress").last).to include("alias" => "ses_smtp", "ports" => "587", "reason" => "Mailer")
    egress_change.update!(state: "rejected")

    post change_access_instance_path(stg), params: { add: "outbound", origin: "instance:#{stg.id}", access_request: { operation: "outbound", destination: "port:lb:https", reason: "health" } }
    grant = ChangeRequest.last
    expect(grant).to have_attributes(target_path: "tf-config/projects/network/access_lb.tf", title: "Grant https on lb to tenant shadetree")
    expect(grant.files.first.dig("access", "state", "grants").sole).to include("from" => "tenant", "source" => "shadetree", "reason" => "health")

    get instance_path(stg, tab: "access") # the grant shows as stg-shadetree's outbound rule, pending in lb's change
    expect(rows("outbound_heading").first).to eq([ "443/tcphttps · on lb", "lb a VM's exposed port", "health", "Pending ##{grant.id}" ])
    get instance_path(stg, tab: "access", add: "outbound", access_request: { destination: "port:lb:https" })
    expect(page.at_css("[data-kind=port] .pick-opt.off .nm small").text).to eq("Change ##{grant.id} for lb's access is being planned: add to it once its plan waits for approval.")

    get instance_path(stg, tab: "access", add: "note", vm: "stg-shadetree", rule: "e000001")
    note = page.at_css("dialog#edit_note_drawer")
    expect(note.at_css("#edit_note_drawer_sub").text).to eq("443/tcp fastly_public, in stg-shadetree's access file")
    expect(note.at_css("input#access_request_reason")["value"]).to eq("rubygems")
    post change_access_instance_path(stg), params: { add: "note", origin: "instance:#{stg.id}", access_request: { operation: "note", id: "e000001", reason: "gems" } }
    expect(ChangeRequest.last.files.first.dig("access", "state", "egress").sole["reason"]).to eq("gems")
    get instance_path(stg, tab: "access", add: "note", vm: "stg-shadetree", rule: "nope")
    expect(page.at_css("dialog")).to be_nil
  end

  it "flags a retired source, one OPNsense can't enforce, one not needed and a missing alias, each with its fix" do
    OpnsenseAlias.create!(name: "gone_meta", alias_type: "urltable", seen_at: 2.days.ago, missing_since: 1.hour.ago)
    access("lb", { "network" => "protected", "host" => "lb-vm.hostilecity.net",
                   "exposures" => { "metrics" => { "ports" => [ "9100" ], "protocol" => "TCP" }, "pg" => { "ports" => [ "5432" ], "protocol" => "TCP" } },
                   "grants" => [ { "id" => "g000011", "exposure" => "metrics", "from" => "instance", "source" => "old-runner", "source_host" => "old-runner-vm.hostilecity.net", "source_network" => "protected" },
                                 { "id" => "g000012", "exposure" => "pg", "from" => "network", "source" => "protected", "reason" => "Health check" } ],
                   "egress" => [ { "id" => "e000011", "alias" => "gone_meta", "ports" => "443", "protocol" => "TCP" } ] })
    get instance_path(lb, tab: "access")
    expect(rows("inbound_heading")).to eq([ [ "9100/tcpmetrics", "old-runner retired old-runner was retired. Remove this rule", "", "Stale" ],
                                            [ "5432/tcppg", "Legacy protected /24 10.27.0.0/24 Legacy protected /24 is on lb's own /24, so OPNsense never sees this traffic. It works until one of them moves.", "Health check", "Not enforced" ] ])
    expect(rows("outbound_heading")).to eq([ [ "443/tcphttps", "gone_meta OPNsense alias gone_meta wasn't in OPNsense at the last sync, so the next plan fails. Recreate it in OPNsense, or remove this rule", "", "Alias missing" ] ])
    expect(page.css("tr.warnrow").size).to eq(2)
    post change_access_instance_path(lb), params: { origin: "instance:#{lb.id}", access_request: { operation: "remove_inbound", id: "g000011" } }
    removal = ChangeRequest.last
    expect(removal.files.first.dig("access", "state", "exposures").keys).to eq([ "pg" ])
    removal.update!(state: "waiting_for_approval")
    get instance_path(lb, tab: "access") # it can't change now: the fixes go, the warnings stay
    expect(rows("outbound_heading").first[1]).to end_with("Recreate it in OPNsense.")
    expect(page.css("button.row-menu-button")).to be_empty

    access("stg-shadetree", stg_state(exposures: https, grants: [ { "id" => "g000021", "exposure" => "https", "from" => "tenant", "source" => "shadetree" } ]))
    get instance_path(stg, tab: "access")
    expect(rows("inbound_heading").first).to eq([ "443/tcphttps", "shadetree protected tenant · 10.27.192.0/28 stg-shadetree is in tenant shadetree, whose VMs reach each other already. Remove this rule", "", "Not needed" ])
    post change_access_instance_path(stg), params: { origin: "instance:#{stg.id}", access_request: { operation: "remove_inbound", id: "nope" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css(".notice-alert").text).to eq("Nothing was opened. That rule isn't there any more")
  end

  it "asks for an unknown network, and takes a legacy VM's grant from its own /24 only once confirmed" do
    get instance_path(fleet, tab: "access", add: "inbound")
    expect(page.at_css("dialog select#access_request_network")).to be_present
    access("fleet", { "network" => "protected", "host" => "fleet-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => [] })
    get instance_path(fleet, tab: "access", add: "inbound")
    drawer = page.at_css("dialog#add_inbound_drawer")
    expect(drawer.at_css("#add_inbound_drawer_sub").text).to eq("To fleet, on the legacy protected /24")
    expect(drawer.at_css("select#access_request_network")).to be_nil
    expect(drawer.at_css("input#access_request_confirm_same_network")).to be_present
    post change_access_instance_path(fleet), params: { add: "inbound", access_request: { operation: "add_inbound", name: "pg", ports: "5432", protocol: "TCP", source_choice: "network:protected" } }
    expect(page.at_css("dialog .notice-alert").text).to include("confirm to record it anyway")
    post change_access_instance_path(fleet), params: { add: "inbound", access_request: { operation: "add_inbound", name: "pg", ports: "5432", protocol: "TCP", source_choice: "network:protected", confirm_same_network: "1" } }
    expect(ChangeRequest.last.files.first.dig("access", "state")).to include("network" => "protected", "exposures" => { "pg" => { "ports" => [ "5432" ], "protocol" => "TCP" } })
    get instance_path(fleet, tab: "access", add: "outbound")
    expect(page.at_css("#add_outbound_drawer_sub").text).to eq("From fleet, on the legacy protected /24")
  end

  it "asks to confirm an outbound rule to a VM on the same legacy /24, which OPNsense never sees" do
    access("lb", { "network" => "protected", "host" => "lb-vm.hostilecity.net", "exposures" => https, "grants" => [], "egress" => [] })
    access("fleet", { "network" => "protected", "host" => "fleet-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => [] })
    get instance_path(fleet, tab: "access", add: "outbound")
    expect(page.at_css("input[value='port:lb:https']")["data-same-network"]).to eq("true")
    expect(page.at_css("dialog input#access_request_confirm_same_network")).to be_present
    post change_access_instance_path(fleet), params: { add: "outbound", origin: "instance:#{fleet.id}", access_request: { operation: "outbound", destination: "port:lb:https" } }
    expect(page.at_css("dialog .notice-alert").text).to include("confirm to record it anyway")
    post change_access_instance_path(fleet), params: { add: "outbound", origin: "instance:#{fleet.id}", access_request: { operation: "outbound", destination: "port:lb:https", confirm_same_network: "1" } }
    expect(ChangeRequest.last.files.first.dig("access", "state", "grants").sole).to include("from" => "instance", "source" => "fleet")
  end

  it "shows a refused form from another VM's drawer on the page it came from" do
    access("stg-shadetree", stg_state(egress:))
    post change_access_instance_path(lb), params: { add: "note", origin: "instance:#{stg.id}", vm: "lb", rule: "nope", access_request: { operation: "note", id: "nope", reason: "x" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("h1").text).to include("stg-shadetree")
    expect(page.at_css(".notice-alert").text).to eq("Nothing was opened. That rule isn't there any more")
  end

  it "offers a private tenant's VM only protected tenants, saying why for the rest, and opens a rule from one (ADR 0024)" do
    homealert = new_tenant!("homealert", posture: "private", interface_identifier: "opt11")
    new_tenant!("runner", posture: "public", interface_identifier: "opt12")
    sec = Instance.create!(tenant: "legacy/homealert", name: "security-vm", address: "module.security-vm", in_git: true, in_state: true, network: "tenant", dns_name: "security-vm.hostilecity.net")
    get instance_path(sec, tab: "access")
    expect(page.at_css("#add_inbound_refused")).to be_nil
    expect(page.at_css("section[aria-labelledby=outbound_heading] .rules-empty p").text)
      .to eq("Every VM in homealert reaches DNS and time only. Private tenants reach the internet by rule only: add one per destination.")
    get instance_path(sec, tab: "access", add: "inbound")
    drawer = page.at_css("dialog#add_inbound_drawer")
    expect(drawer.css(".pick-grp").map { [ _1.at_css("h3").text, _1.css(".pick-opt").map { |o| o.at_css(".nm").text.squish } ] }).to eq([
      [ "Tenants", [ "fleet Protected · 0 VMs", "homealert Same tenant: already allowed.", "runner Public: private never takes traffic from public tenants.", "shadetree Protected · 1 VM" ] ],
      [ "Legacy /24s and their VMs", [ "None offered Private takes only protected tenants. Move the source into one first." ] ],
      [ "Internet", [ "Internet (port forward) Private never takes internet traffic." ] ]
    ])
    expect(drawer.css("input[name='access_request[source_choice]']:not([disabled])").map { _1["value"] }).to eq([ "tenant:fleet", "tenant:shadetree" ])

    post change_access_instance_path(sec), params: { add: "inbound", origin: "instance:#{sec.id}",
                                                     access_request: { operation: "add_inbound", name: "https", ports: "443", protocol: "TCP", source_choice: "tenant:runner" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("dialog .notice-alert").text).to eq("Nothing was opened. Security-vm is in a private tenant, which takes grants only from protected tenants")
    post change_access_instance_path(sec), params: { add: "inbound", origin: "instance:#{sec.id}",
                                                     access_request: { operation: "add_inbound", name: "https", ports: "443", protocol: "TCP", source_choice: "instance:lb" } }
    expect(page.at_css("dialog .notice-alert").text).to eq("Nothing was opened. Security-vm is in a private tenant, which takes grants only from protected tenants")
    post change_access_instance_path(sec), params: { add: "inbound", origin: "instance:#{sec.id}",
                                                     access_request: { operation: "add_inbound", name: "https", ports: "443", protocol: "TCP", source_choice: "tenant:shadetree" } }
    change = ChangeRequest.last
    expect(response).to redirect_to(change_request_path(change))
    expect(change.files.first.dig("access", "state")).to include("tenant" => homealert.key, "grants" => [ include("from" => "tenant", "source" => "shadetree") ])
  end

  it "shows a public tenant's VM the web out built in, and offers it every source, the internet with a nudge to the tunnel" do
    new_tenant!("platform", posture: "public", interface_identifier: "opt12")
    web = Instance.create!(tenant: "legacy/platform", name: "edge-vm", address: "module.edge-vm", in_git: true, in_state: true, network: "tenant", dns_name: "edge-vm.hostilecity.net")
    access("edge-vm", { "network" => "tenant", "tenant" => "platform", "host" => "edge-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => egress })
    get instance_path(web, tab: "access")
    expect(rows("outbound_heading").last(2)).to eq([ [ "80, 443http, https", "Internet public posture", "Web out, for every public tenant", "Built in" ],
                                                    [ "Anyall ports", "Anything else blocked", "Every other destination", "Built in" ] ])
    get instance_path(web, tab: "access", add: "inbound")
    drawer = page.at_css("dialog#add_inbound_drawer")
    expect(drawer.css(".pick-grp h3").map(&:text)).to eq([ "Tenants", "VMs on a legacy /24", "Legacy /24s", "Internet" ])
    expect(drawer.css("input[type=radio][disabled]").map { _1["value"] }).to eq([ "tenant:platform" ])
  end

  describe "Sync now (ACCESS-EGRESS)" do
    it "says the aliases haven't been read, and reads them once OPNsense is set up, back to the page it came from" do
      OpnsenseAlias.delete_all
      get instance_path(fleet, tab: "access")
      expect(page.text).to include("OPNsense's aliases haven't been read yet")
      post sync_aliases_path, params: { instance_id: fleet.id }
      expect(response).to redirect_to(instance_path(fleet, tab: "access"))
      expect(flash[:alert]).to eq("Set up OPNsense in Settings, Integrations first.")
      Integration.transaction { Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator) }
      expect { post sync_aliases_path }.to change { Run.where(job_type: "alias_sync").count }.by(1)
      expect(response).to redirect_to(instances_path)
      expect(flash[:notice]).to eq("Reading OPNsense's aliases.")
      post sync_aliases_path, params: { tenant_key: "shadetree" }
      expect(response).to redirect_to(tenant_path("shadetree", tab: "access"))
      expect(flash[:notice]).to eq("A read of OPNsense's aliases is already on its way.")
    end
  end
end

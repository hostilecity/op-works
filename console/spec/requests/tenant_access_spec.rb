require "rails_helper"

# A tenant's Access tab (ACCESS-SEGMENTS; ACCESS-V3, mockup access-v3-tenant.html): the rule lists for all its VMs, each
# inbound rule naming its VM, what it may reach in other tenants, and the drawers, Add inbound rule asking for the VM.
RSpec.describe "Tenant access", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:shadetree) { new_tenant!("shadetree", posture: "protected", subnet: "10.27.192.0/28", interface_identifier: "opt9") }
  let!(:fleet_tenant) { new_tenant!("fleet", posture: "protected", subnet: "10.27.192.16/28", interface_identifier: "opt10") }
  let!(:stg) { Instance.create!(tenant: "legacy/shadetree", name: "stg-shadetree", address: "module.stg-shadetree", in_git: true, in_state: true, network: "tenant", dns_name: "stg-shadetree-vm.hostilecity.net") }
  let!(:prod) { Instance.create!(tenant: "legacy/shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true, network: "public", dns_name: "shadetree-vm.hostilecity.net") }
  let!(:lb) { Instance.create!(tenant: "legacy/platform", name: "lb", address: "module.lb", in_git: true, in_state: true, network: "protected", dns_name: "lb-vm.hostilecity.net") }

  def page = Nokogiri::HTML(response.body)

  def rows(heading) = page.css("section[aria-labelledby=#{heading}] tbody tr").map { |tr| tr.css("td").first(4).map { _1.text.squish } }

  def access(name, state, state_name: "applied", **attributes)
    merged = state_name == "applied" ? { merge_sha: "c" * 40, merged_at: Time.current } : { pr_number: 71, head_sha: "b" * 40 }
    ChangeRequest.create!(root: "network", title: "Allow lb on 443/tcp into #{name}", kind: "access", state: state_name, **merged,
                          files: [ { "access" => { "name" => name, "state" => state } } ], **ChangeRequest.requested_by(operator), **attributes)
  end

  def https = { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } }

  let(:stg_state) do
    { "network" => "tenant", "tenant" => "shadetree", "host" => "stg-shadetree-vm.hostilecity.net", "exposures" => https,
      "grants" => [ { "id" => "g000001", "exposure" => "https", "from" => "network", "source" => "public", "reason" => "tunnel" } ],
      "egress" => [ { "id" => "e000001", "alias" => "fastly_public", "ports" => "443", "protocol" => "TCP", "reason" => "rubygems" } ] }
  end

  before { OpnsenseAlias.create!(name: "fastly_public", alias_type: "urltable", seen_at: 1.minute.ago) }

  it "lists every VM's rules, naming each, the tenant's outbound rules, and what it may reach in other tenants" do
    access("stg-shadetree", stg_state)
    access("lb", { "network" => "protected", "host" => "lb-vm.hostilecity.net", "exposures" => https, "egress" => [],
                   "grants" => [ { "id" => "g000009", "exposure" => "https", "from" => "tenant", "source" => "shadetree", "reason" => "health" } ] })
    change = access("stg-shadetree", stg_state.merge("grants" => []), state_name: "waiting_for_approval")
    get tenant_path("shadetree", tab: "access")
    expect(page.at_css("nav.tab-bar a[aria-current=page]").text.squish).to eq("Access1 (1 pending)")
    expect(page.at_css(".posture-strip").text.squish).to start_with("Protected · tenant shadetree Inside tenant: open")
    expect(rows("inbound_heading")).to eq([ [ "443/tcphttps · on stg-shadetree", "Legacy public /24 10.28.0.0/24", "tunnel", "Removing ##{change.id}" ],
                                            [ "Anyall ports", "shadetree same tenant", "VMs in one tenant reach each other", "Built in" ],
                                            [ "22/tcpssh · every VM", "Management network not read yet", "SSH for services, backups and deploys. The next plan of main's network project records where it comes from.", "Built in" ] ])
    expect(rows("outbound_heading").first).to eq([ "443/tcphttps", "fastly_public OPNsense alias · URL table", "rubygems", "Active" ])
    expect(rows("others_heading")).to eq([ [ "443/tcphttps · on lb", "lb a VM's exposed port", "health", "Active" ] ])
    expect(page.css("button.row-menu-button").map { _1["aria-label"] }).to eq([ "Actions for 443/tcp fastly_public on stg-shadetree", "Actions for 443/tcp lb on lb" ])

    get tenant_path("shadetree", tab: "access", add: "note", vm: "lb", rule: "g000009")
    expect(page.at_css("dialog#edit_note_drawer input#access_request_reason")["value"]).to eq("health")
    get tenant_path("shadetree", tab: "access", add: "note", vm: "ghost", rule: "g000009")
    expect(page.at_css("dialog")).to be_nil
  end

  it "asks for the VM first in Add inbound rule, and shows a refused one again on the tenant's page" do
    get tenant_path("shadetree", tab: "access", add: "inbound")
    drawer = page.at_css("dialog#add_inbound_drawer")
    expect(drawer.css("select#inbound_vm option").map { [ _1["value"], _1["selected"] ] }).to eq([ [ "stg-shadetree", "selected" ] ]) # its VMs on its network, not the legacy namesake's others
    expect(drawer.at_css("form[method=get]")["action"]).to eq(tenant_path("shadetree", tab: "access"))
    get tenant_path("shadetree", tab: "access", add: "inbound", vm: "stg-shadetree")
    expect(page.at_css("dialog form.drawer-form")["action"]).to eq(change_access_instance_path(stg))
    expect(page.at_css("dialog input[name=origin]")["value"]).to eq("tenant:shadetree")

    post change_access_instance_path(stg), params: { add: "inbound", origin: "tenant:shadetree", access_request: { operation: "add_inbound", name: "https", ports: "443", protocol: "TCP", source_choice: "internet:", wan_port: "8443" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("h1").text).to include("shadetree")
    expect(page.at_css("nav.tab-bar a[aria-current=page]").text.squish).to eq("Access")
    expect(page.at_css("dialog .notice-alert").text).to eq("Nothing was opened. Stg-shadetree is in a protected tenant, which takes no grants from the internet")
    expect(page.at_css("dialog select#inbound_vm option[selected]")["value"]).to eq("stg-shadetree")
  end

  it "keeps the tenant's outbound rules in the file that holds them already, else its first VM's, and refuses them until one is on its network" do
    api = Instance.create!(tenant: "legacy/shadetree", name: "api", address: "module.api", in_git: true, in_state: true, network: "tenant", dns_name: "api-vm.hostilecity.net")
    get tenant_path("shadetree", tab: "access", add: "outbound")
    expect(page.at_css("dialog form.drawer-form")["action"]).to eq(change_access_instance_path(api)) # none holds any: the first by name
    access("stg-shadetree", stg_state)
    get tenant_path("shadetree", tab: "access", add: "outbound")
    expect(page.at_css("dialog form.drawer-form")["action"]).to eq(change_access_instance_path(stg)) # stg-shadetree's file holds them: they stay there
    expect(page.at_css("section[aria-labelledby=outbound_heading] .sub").text).to eq("From shadetree, for all its VMs · kept in stg-shadetree's access file")
    expect(page.at_css("dialog .plan-box").text.squish).to include("For every VM in shadetree; kept in stg-shadetree's access file")
    get instance_path(api, tab: "access", add: "outbound") # from another VM of the tenant, too
    expect(page.at_css("dialog form.drawer-form")["action"]).to eq(change_access_instance_path(stg))
    api.update!(network: "protected")
    expect(page.at_css("#add_outbound_drawer_sub").text).to eq("From tenant shadetree (protected), for all its VMs")
    stg.update!(network: "protected")
    get tenant_path("shadetree", tab: "access", add: "outbound")
    expect(page.at_css("#add_outbound_refused").text).to eq("None of shadetree's VMs is on its network yet: add outbound rules once one is.")
    expect(page.at_css("dialog")).to be_nil
  end

  it "keeps a legacy tenant's outbound rules each its VM's, and says when a tenant has no VMs" do
    access("shadetree", { "network" => "public", "host" => "shadetree-vm.hostilecity.net", "exposures" => {}, "grants" => [],
                          "egress" => [ { "id" => "e000002", "alias" => "fastly_public", "ports" => "443", "protocol" => "TCP" } ] })
    get legacy_tenant_path("shadetree", tab: "access")
    expect(page.at_css(".posture-strip").text.squish).to start_with("Legacy /24 · legacy tenant shadetree: its VMs are on the legacy /24s Same /24: not filtered")
    expect(rows("outbound_heading")).to eq([ [ "443/tcphttps", "fastly_public OPNsense alias · URL table · from shadetree", "", "Active" ] ])
    expect(page.at_css("#add_outbound_refused").text).to eq("Each VM on a legacy /24 keeps its own outbound rules: add one on its Access tab.")
    expect(page.at_css(".rules-empty").text.squish).to start_with("No inbound rules Nothing reaches shadetree's VMs through OPNsense.")

    get tenant_path("fleet", tab: "access")
    expect(page.at_css("#add_inbound_refused").text).to eq("fleet has no VMs yet: a rule is about one of them.")
  end
end

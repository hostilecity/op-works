require "rails_helper"

# A VM's Network card (ACCESS-PORTS; mockups access-v4-vm.html, access-v4-expose.html, access-v4-vm-states.html): its
# exposed ports and who reaches each, Expose port and Remove saved at once with no change; no tab of its own.
RSpec.describe "Network card", :signed_in, type: :request do
  let!(:shadetree) { new_tenant!("shadetree", posture: "protected", subnet: "10.27.192.0/28", interface_identifier: "opt9") }
  let!(:fleet) { new_tenant!("fleet", posture: "protected", subnet: "10.27.192.16/28") }
  let!(:stg) { placed_vm!("shadetree", "stg-shadetree") }
  let(:vms) { { "stg-shadetree" => { "host" => "stg-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } } }
  let(:rules) do
    [ { "id" => "r000001", "from" => "instance", "source" => "lb", "source_host" => "lb.hostilecity.net", "source_network" => "protected", "targets" => [ { "id" => "g7554d1", "vm" => "stg-shadetree", "port" => "https" } ] },
      { "id" => "r000002", "from" => "tenant", "source" => "fleet", "targets" => [ { "id" => "t000001", "vm" => "stg-shadetree", "port" => "https" } ] } ]
  end

  def page = Nokogiri::HTML(response.body)

  # Each exposed port: [ its ports, its name and who reaches it ].
  def ports = card.css(".po[id^=port-]").map { |row| [ row.at_css(".pt2").text, row.at_css("div").text.squish ] }

  def card = page.at_css("section[aria-labelledby=network_heading]")

  before { legacy_vm!("lb") }

  it "lists each exposed port and the sources whose rules reach it, linking to the tenant's Network tab, with no tab of its own" do
    exposed!(stg, "https")
    exposed!(stg, "postgres", "5432")
    tenant_file!("shadetree", { "vms" => vms, "rules" => rules })
    get instance_path(stg)
    expect(page.css("nav.tabs a").map(&:text)).to eq(%w[Overview Services Disks Settings])
    expect(ports).to eq([ [ "443", "https lb Tenant fleet" ], [ "5432", "postgres Nobody outside shadetree" ] ])
    expect(card.css(".np-source").map { _1["href"] }).to eq([ tenant_path("shadetree", tab: "access", anchor: "rule-r000001"), tenant_path("shadetree", tab: "access", anchor: "rule-r000002") ])
    expect(card.at_css("#expose_port")["href"]).to eq(instance_path(stg, dialog: "expose"))
    expect(card.at_css("#port-https .mr a")["href"]).to eq(instance_path(stg, dialog: "unexpose", exposure: "https"))
    get instance_path(stg, tab: "access")
    expect(page.at_css("nav.tabs a[aria-current=page]").text).to eq("Overview")
  end

  it "exposes a port from its dialog at once, with no change, and shows a refused one again" do
    exposed!(stg, "https")
    get instance_path(stg, dialog: "expose")
    dialog = page.at_css("#expose_dialog")
    expect(dialog.css("label.preset").map { _1.text.squish }).to eq([ "HTTPS 443/tcp exposed", "SSH 22/tcp", "Custom any port" ])
    expect(dialog.at_css("#expose_preset_https")["disabled"]).to be_present
    expect(dialog.at_css("#expose_preset_ssh")["checked"]).to be_present
    # Custom's own fields are empty and ask for nothing: without script they are hidden by style, and could keep the form from being sent.
    fields = dialog.css(".custom-only input")
    expect(fields.map { [ _1["value"].to_s, _1.key?("required"), _1.key?("pattern") ] }).to eq([ [ "", false, false ] ] * 2)
    # What a hidden field has is never taken for a preset.
    expect { post expose_instance_path(stg), params: { preset: "ssh", expose_request: { name: "Oops", ports: "2222", protocol: "UDP" } } }.not_to change(ChangeRequest, :count)
    expect(response).to redirect_to(instance_path(stg, anchor: "network_heading"))
    expect(flash[:notice]).to eq("Exposed ssh on stg-shadetree. It changes no rule: add it to a rule on stg-shadetree's tenant's Network tab.")
    expect(stg.port_exposures.map { [ _1.name, _1.label ] }).to eq([ %w[https 443/tcp], %w[ssh 22/tcp] ])

    post expose_instance_path(stg), params: { preset: "custom", expose_request: { name: "ssh", ports: "2222", protocol: "UDP" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#expose_dialog [role=alert]").text.squish).to eq("Nothing was exposed. Name is exposed already on this instance")
    expect([ page.at_css("#expose_request_name")["value"], page.at_css("#expose_request_ports")["value"], page.at_css("#expose_request_protocol option[selected]")["value"] ]).to eq(%w[ssh 2222 UDP])
    expect(page.at_css("#expose_preset_custom")["checked"]).to be_present
    get instance_path(stg, dialog: "expose", preset: "custom")
    expect(page.at_css("#expose_preset_custom")["checked"]).to be_present
  end

  it "removes a port no rule uses at once, and says which rules use one" do
    exposed!(stg, "https")
    exposed!(stg, "postgres", "5432")
    tenant_file!("shadetree", { "vms" => vms, "rules" => rules })
    get instance_path(stg, dialog: "unexpose", exposure: "postgres")
    expect(page.at_css("#unexpose_dialog h2").text).to eq("Stop exposing postgres on stg-shadetree?")
    post unexpose_instance_path(stg), params: { expose_request: { name: "postgres" } }
    expect(response).to redirect_to(instance_path(stg, anchor: "network_heading"))
    expect(flash[:notice]).to eq("postgres is no longer exposed on stg-shadetree.")

    get instance_path(stg, dialog: "unexpose", exposure: "https")
    dialog = page.at_css("#unexpose_dialog")
    expect(dialog.at_css("h2").text).to eq("Can't stop exposing https")
    expect(dialog.at_css(".refuse").text.squish).to eq("lb's rule and Tenant fleet's rule use this port. Remove it from the rules first.")
    expect(dialog.css(".refuse a").map { _1["href"] }.first).to eq(tenant_path("shadetree", tab: "access", drawer: "edit", rule: "r000001"))
    post unexpose_instance_path(stg), params: { expose_request: { name: "https" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#unexpose_dialog h2").text).to eq("Can't stop exposing https")
  end

  it "shows a port only a rule names, never removed here, and a port a pending change adds a source to" do
    tenant_file!("shadetree", { "vms" => vms, "rules" => [ rules.first ] })
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "waiting_for_approval", pr_number: 74, head_sha: "b" * 40,
                          files: [ { "tenant_access" => { "tenant" => "shadetree", "state" => { "tenant" => "shadetree", "vms" => vms, "rules" => rules, "egress" => [] } } } ], **ChangeRequest.requested_by(operator))
    get instance_path(stg)
    expect(ports).to eq([ [ "443", "https lb Tenant fleet (pending) Pending" ] ])
    expect(card.css(".mr")).to be_empty
    get instance_path(stg, dialog: "unexpose", exposure: "https")
    expect(page.at_css("#unexpose_dialog")).to be_nil
  end

  it "tags a source Pending when an open change only adds this port to its rule" do
    exposed!(stg, "https")
    exposed!(stg, "postgres", "5432")
    vms_both = { "stg-shadetree" => { "host" => "stg-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" }, "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } }
    tenant_file!("shadetree", { "vms" => vms, "rules" => rules })
    edited = rules.last.merge("targets" => rules.last["targets"] + [ { "id" => "t000005", "vm" => "stg-shadetree", "port" => "postgres" } ])
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "waiting_for_approval", pr_number: 74, head_sha: "b" * 40,
                          files: [ { "tenant_access" => { "tenant" => "shadetree", "state" => { "tenant" => "shadetree", "vms" => vms_both, "rules" => [ rules.first, edited ], "egress" => [] } } } ],
                          **ChangeRequest.requested_by(operator))
    get instance_path(stg)
    expect(ports).to eq([ [ "443", "https lb Tenant fleet" ], [ "5432", "postgres Tenant fleet (pending) Pending" ] ])
  end

  it "offers quick presets when nothing is exposed, and is read-only on a legacy /24" do
    get instance_path(stg)
    expect(card.text.squish).to eq("Who can reach itExpose a port No exposed ports. Expose HTTPS 443 Expose SSH 22 InternetNot online Set up Cloudflare first 22SSHThe management network, always")
    lb = Instance.find_by!(name: "lb")
    get instance_path(lb, dialog: "expose")
    expect(card.at_css(".legacy-note").text.squish).to eq("lb is on a legacy /24: read-only.")
    expect(card.text.squish).to include("No exposed ports.")
    expect(page.at_css("#expose_dialog, #expose_port")).to be_nil

    vm_file!("lb", { "network" => "protected", "host" => "lb.hostilecity.net", "exposures" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" }, "ssh" => { "ports" => [ "22" ], "protocol" => "TCP" } },
                     "grants" => [ { "id" => "g000005", "exposure" => "https", "from" => "network", "source" => "public" } ], "egress" => [] })
    get instance_path(lb)
    expect(ports).to eq([ [ "443", "https The legacy public /24" ], [ "22", "ssh Nobody outside platform (Legacy)" ] ])
  end

  it "lists in the Retire dialog the rules a retire takes the VM out of" do
    tenant_file!("shadetree", { "vms" => vms, "rules" => rules })
    allow_any_instance_of(RetireRequest).to receive(:generated?).and_return(true)
    get instance_path(stg, tab: "settings", dialog: "retire")
    expect(page.css("#retire_removed li").map { _1.text.squish }).to eq([ "shadetree's rule for lb, left with no instance", "shadetree's rule for tenant fleet, left with no instance" ])
    expect(page.css("#retire_removed a").map { _1["href"] }).to eq([ tenant_path("shadetree", tab: "access", anchor: "rule-r000001"), tenant_path("shadetree", tab: "access", anchor: "rule-r000002") ])
  end
end

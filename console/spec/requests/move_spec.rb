require "rails_helper"

# Move to tenant on an instance's Settings tab (ACCESS-SEGMENTS, ADR 0021 section 4; mockup instance-v2-settings.html).
RSpec.describe "Move to tenant", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let(:converted) do
    { "name" => "sandbox", "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "Hard disk 1", "fleet_agent" => true }
  end
  let!(:sandbox) do
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, ipv4: "10.27.0.22", dns_name: "sandbox-vm.hostilecity.net",
                     network: "public", file_values: converted, observed_at: Time.current)
  end

  def page = Nokogiri::HTML(response.body)

  def card = page.at_css("section#move")

  # The mapped tenant fleet, and a VM of legacy fleet already on its port group, so legacy fleet's root keeps the lookup.
  def tenant(state: "ready", kept: true)
    new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state:, interface_identifier: "opt9", root_written: true).tap { mapped_vm! if kept }
  end

  it "says no new tenant holds its legacy tenant's VMs yet, then offers the move with what holds the old address" do
    get instance_path(sandbox, tab: "settings")
    expect(card.at_css("h2").text).to eq("Network")
    expect(card.text).to include("On a legacy /24", "sandbox moves out of fleet (Legacy) into a new tenant with TENANT-MOVE")
    expect(card.at_css("form")).to be_nil

    tenant
    get instance_path(sandbox, tab: "settings")
    expect(card.at_css("h2").text).to eq("Move to tenant fleet")
    expect(card.text.squish).to include("sandbox is on a legacy /24 (10.27.0.22)", "protected, VLAN 2701, 10.27.192.0/28, 1 of 13 addresses used",
                                        "Its address changes from 10.27.0.22", "fleet-cmdb's host record", "TRUSTED_PROXIES", "Its network must use DHCP",
                                        "Grants to sandbox name its DNS record", "No VM has a grant from it")
    expect(card.text).not_to include("Its egress") # it has none
    expect(card.at_css("form")["action"]).to eq(move_instance_path(sandbox))
    expect(card.at_css("label[for=confirm_move_name]").text).to eq("Type sandbox to confirm")
    expect(card.text).not_to include("stops being a shortcut")
    Instance.create!(tenant: "legacy/shadetree", name: "web", address: "module.web", in_git: true, in_state: true, network: "public")
    get instance_path(sandbox, tab: "settings")
    expect(card.text.squish).to include("Its legacy /24 stops being a shortcut.", "VMs still on that /24, which reach it directly today: web.")

    post move_instance_path(sandbox, confirm_name: "sandbx") # typed wrong: nothing is done, and only the move's form says so
    expect(response).to have_http_status(:unprocessable_content)
    expect(card.at_css("#confirm_move_name_error").text).to include("Nothing was done: type sandbox exactly to confirm.")
    expect(page.at_css("#confirm_name_error")).to be_nil
    expect(ChangeRequest.count).to eq(0)

    post move_instance_path(sandbox, confirm_name: "sandbox")
    change = ChangeRequest.sole
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to eq("Moving sandbox onto tenant fleet's network. The worker is opening the pull request and planning it.")
    expect(change).to have_attributes(kind: "move", title: "Move sandbox onto tenant fleet's network")

    post move_instance_path(sandbox, confirm_name: "sandbox") # one at a time
    expect(response).to have_http_status(:unprocessable_content)
    expect(card.text).to include("sandbox already has a change waiting (##{change.id})")

    change.update!(state: "applied", merge_sha: "c" * 40, merged_at: 1.second.from_now)
    get instance_path(sandbox, tab: "settings")
    expect(card.text.squish).to include("On tenant fleet's network: protected, VLAN 2701, 10.27.192.0/28. Its file stays in fleet (Legacy) Legacy's root.")
    expect(page.css("dl div").map { _1.css("dt, dd").map(&:text).join(" ").squish }).to include("Network Tenant fleet")
    get instance_path(sandbox, tab: "access")
    expect(page.text).to include("Network: tenant fleet")
  end

  it "shows the move with the form errors when it is refused under the lock" do
    tenant
    allow_any_instance_of(MoveRequest).to receive(:refusal).and_return(nil, "Tenant fleet is full: its /28 has room for 13 VMs.")
    post move_instance_path(sandbox, confirm_name: "sandbox")
    expect(response).to have_http_status(:unprocessable_content)
    expect(card.text).to include("Tenant fleet is full")
    expect(ChangeRequest.count).to eq(0)
  end

  it "refuses the console's own VM with a link to its runbook, and a hand-written file until it is converted" do
    tenant
    console = Instance.create!(tenant: "legacy/platform", name: "console", address: "module.console", in_git: true, in_state: true, network: "protected")
    new_tenant!("platform", posture: "protected", vlan_id: 2702, subnet: "10.27.192.16/28", state: "ready", interface_identifier: "opt10", root_written: true)
    mapped_vm!("legacy/platform", name: "kept-platform")
    get instance_path(console, tab: "settings")
    expect(card.text).to include("runs the console's worker, which a move would cut off mid-run: the owner moves it by hand, last, with the runbook.")
    expect(card.at_css("a")["href"]).to eq("https://github.com/hostilecity/op-works/blob/main/docs/runbooks/move-console-to-tenant.md")
    expect(page.css("dl div").map { _1.css("dt, dd").map(&:text).join(" ").squish }).to include("Network Legacy protected /24") # as the last plan read main's file
    expect(card.at_css("form")).to be_nil
    post move_instance_path(console, confirm_name: "console")
    expect(response).to have_http_status(:unprocessable_content)
    expect(ChangeRequest.count).to eq(0)

    sandbox.update!(file_values: nil)
    get instance_path(sandbox, tab: "settings")
    expect(card.text).to include("instance_sandbox.tf is hand-written: convert it to the generated form first")
    expect(card.at_css("a")).to be_nil
  end

  it "says the VM's egress follows it, when it has some (review of #230)" do
    tenant
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "c" * 40, merged_at: Time.current, **ChangeRequest.requested_by(operator),
                          files: [ { "access" => { "name" => "sandbox", "state" => { "network" => "public", "host" => "sandbox-vm.hostilecity.net", "exposures" => {}, "grants" => [],
                                                                                         "egress" => [ { "id" => "e000001", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] } } } ])
    get instance_path(sandbox, tab: "settings")
    expect(card.text.squish).to include("Its egress (smtp_relay 587/tcp) follows it", "leaving out any the tenant has already")
  end
end

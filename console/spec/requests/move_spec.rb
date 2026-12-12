require "rails_helper"

# Move to tenant on an instance's Settings tab (ACCESS-SEGMENTS, ADR 0021 section 4; mockup instance-v2-settings.html).
RSpec.describe "Move to tenant", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:sandbox) { Instance.create!(project: "fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, ipv4: "10.27.0.22", dns_name: "sandbox-vm.hostilecity.net") }

  def page = Nokogiri::HTML(response.body)

  def card = page.at_css("section#move")

  def tenant(state: "ready") = Tenant.create!(project: "fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state:, interface_identifier: "opt9")

  it "says the project has no tenant yet, then offers the move with what holds the old address" do
    get instance_path(sandbox, tab: "settings")
    expect(card.at_css("h2").text).to eq("Network")
    expect(card.text).to include("On a legacy /24", "fleet has no tenant yet: create it on the project's page")
    expect(card.at_css("form")).to be_nil

    tenant
    get instance_path(sandbox, tab: "settings")
    expect(card.at_css("h2").text).to eq("Move to tenant fleet")
    expect(card.text.squish).to include("sandbox is on a legacy /24 (10.27.0.22)", "protected, VLAN 2701, 10.27.192.0/28, 0 of 13 addresses used",
                                        "Its address changes from 10.27.0.22", "fleet-cmdb's host record", "TRUSTED_PROXIES", "Grants to sandbox follow its DNS name")
    expect(card.at_css("form")["action"]).to eq(move_instance_path(sandbox))

    post move_instance_path(sandbox)
    change = ChangeRequest.sole
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to eq("Moving sandbox into tenant fleet. The worker is opening the pull request and planning it.")
    expect(change).to have_attributes(kind: "move", title: "Move sandbox into tenant fleet")

    post move_instance_path(sandbox) # one at a time
    expect(response).to have_http_status(:unprocessable_content)
    expect(card.text).to include("sandbox already has a change waiting (##{change.id})")

    change.update!(state: "applied", merge_sha: "c" * 40, merged_at: Time.current)
    get instance_path(sandbox, tab: "settings")
    expect(card.text.squish).to include("In tenant fleet: protected, VLAN 2701, 10.27.192.0/28.")
    expect(page.css("dl div").map { _1.css("dt, dd").map(&:text).join(" ").squish }).to include("Network Tenant fleet")
    get instance_path(sandbox, tab: "access") # grants for VMs in a tenant come next
    expect(page.text).to include("sandbox is in tenant fleet: grants for VMs in a tenant aren't built yet")
  end

  it "shows the move with the form errors when it is refused under the lock" do
    tenant
    allow_any_instance_of(MoveRequest).to receive(:refusal).and_return(nil, "fleet's tenant is full: its /28 has room for 13 VMs.")
    post move_instance_path(sandbox)
    expect(response).to have_http_status(:unprocessable_content)
    expect(card.text).to include("fleet's tenant is full")
    expect(ChangeRequest.count).to eq(0)
  end
end

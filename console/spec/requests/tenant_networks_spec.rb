require "rails_helper"

# A new tenant's network and its deletion (ACCESS-SEGMENTS part 5): Delete, Cancel or Clear, once the tenant's name is
# typed, on the tenant's page (PROJECT-PAGES, TENANT-RENAME), at the foot of its Settings tab.
RSpec.describe "Tenants", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:tenant) { new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9") }

  def page = Nokogiri::HTML(response.body)

  def card = page.at_css("section#delete")

  def main(step = "assign")
    ChangeRequest.create!(root: "network", title: "x", kind: "tenant", state: "applied", merge_sha: "d" * 40, merged_at: Time.current,
                          files: [ { "tenants" => { "tenant" => "fleet", "step" => step, "entries" => Tenant.file_entries } } ], **ChangeRequest.requested_by(operator))
  end

  it "shows the tenant, and deletes it once its name is typed, starting with the change that drops its rules" do
    main
    get tenant_path("fleet", tab: "settings")
    expect(page.text.squish).to include("VLAN 2701", "10.27.192.0/28", "10.27.192.1", "t_fleet, opt9")
    expect(card.at_css("h2").text).to eq("Delete tenant fleet")
    expect(card.css("ol li").map(&:text)).to eq([ "A change of the network project removes its rules, Kea subnet and alias from opt9.",
                                                   "The worker unassigns t_fleet in OPNsense and takes it out of Kea's interfaces.",
                                                   "A change removes its VLAN device (network project), then its port group (host root), under one approval.",
                                                   "The row goes, and its changes' pull requests still open on GitHub are closed." ])
    expect(card.at_css("label[for=confirm_tenant_name]").text).to eq("Type fleet to confirm")

    post delete_tenant_path("fleet"), params: { confirm_name: "flet" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(card.at_css("#confirm_tenant_name_error").text).to include("type fleet exactly")
    expect(page.at_css("h1").text).to eq("fleet") # the tenant's page again, on its Settings tab
    # The card is at the foot of the page: a note at the top links to it, and focus goes to the field.
    expect(page.at_css(".notice-alert[role=alert]").text.squish).to eq("Nothing was done, as it wasn't confirmed: see the tenant's card.")
    expect(page.at_css(".notice-alert a")["href"]).to eq("#delete")
    expect(card.at_css("input#confirm_tenant_name")["autofocus"]).to eq("autofocus")
    expect(page.at_css("nav.tabs a[aria-current=page]").text).to eq("Settings")
    expect(tenant.reload.state).to eq("ready")

    post delete_tenant_path("fleet"), params: { confirm_name: "fleet" }
    change = ChangeRequest.find_by!(kind: "tenant", state: "proposing")
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to eq("Deleting tenant fleet. It needs your approval once it is ready.")

    get tenant_path("fleet", tab: "settings")
    expect(card.at_css("h2").text).to eq("Continue deleting tenant fleet")
    expect(card.text.squish).to include("Deleting: change ##{change.id} (proposing)", "Can't continue deleting now", "Change ##{change.id} for the tenants file is still open")
    expect(card.at_css("form")).to be_nil
  end

  it "says why it refuses, under the lock too, and cancels a fallback by starting the unassignment" do
    tenant.update!(state: "awaiting_assignment", interface_identifier: nil)
    main("create")
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, network: "tenant")
    get tenant_path("fleet", tab: "settings")
    expect(card.at_css("h2").text).to eq("Cancel tenant fleet")
    expect(card.text).to include("Gives up on the assignment OPNsense refused", "sandbox is in tenant fleet")
    post delete_tenant_path("fleet"), params: { confirm_name: "fleet" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(card.text).to include("sandbox is in tenant fleet")
    expect(page.at_css(".notice-alert[role=alert]").text.squish).to eq("Nothing was done, as it was refused: see the tenant's card.")
    expect(card.at_css("h2#delete_heading").to_h.slice("tabindex", "autofocus")).to eq("tabindex" => "-1", "autofocus" => "autofocus")

    Instance.update_all(network: "public")
    post delete_tenant_path("fleet"), params: { confirm_name: "fleet" }
    run = Run.find_by!(job_type: "tenant_unassign")
    expect(response).to redirect_to(run_path(run))
    expect(flash[:notice]).to eq("Deleting tenant fleet: the worker is unassigning its interface in OPNsense.")
  end

  it "takes the owner's hand step after OPNsense refused the unassignment, and clears a row main never held" do
    tenant.update!(state: "deleting", interface_identifier: nil, note: "OPNsense refused. Unassign t_fleet by hand.")
    main("create")
    get tenant_path("fleet", tab: "settings")
    expect(card.text).to include("Unassign t_fleet by hand")
    expect(card.at_css("form[action='#{unassigned_tenant_path('fleet')}'] button").text).to eq("I've unassigned t_fleet")
    post unassigned_tenant_path("fleet")
    run = Run.find_by!(job_type: "tenant_unassign")
    expect(run.parameters).to eq("tenant" => "fleet", "step" => "verify")
    expect(response).to redirect_to(run_path(run))
    post unassigned_tenant_path("fleet") # one at a time
    expect(response).to redirect_to(tenant_path("fleet", tab: "settings", anchor: "delete"))
    expect(flash[:alert]).to eq("Tenant fleet isn't waiting for its interface to be unassigned.")

    Run.where(job_type: "tenant_unassign").update_all(state: "cancelled")
    tenant.update!(note: "#{Runs::TenantUnassignJob::UNCHECKED} OPNsense's key can't read its assignments or interfaces.")
    get tenant_path("fleet", tab: "settings")
    expect(card.at_css("form[action='#{unassigned_tenant_path('fleet')}'] button").text).to eq("Confirm again: t_fleet is unassigned")
    expect(card.text).to include("Continue deleting below: the worker tries the unassignment itself again")
    post unassigned_tenant_path("fleet")
    expect(Run.where(job_type: "tenant_unassign").order(:id).last.parameters).to eq("tenant" => "fleet", "step" => "confirm")
    expect(flash[:notice]).to eq("Going on with t_fleet unassigned, as you confirmed.")

    ChangeRequest.delete_all
    Run.delete_all
    tenant.update!(state: "creating", note: nil)
    get tenant_path("fleet", tab: "settings")
    expect(card.at_css("h2").text).to eq("Clear tenant fleet")
    expect(card.css("ol li").size).to eq(1)
    post delete_tenant_path("fleet"), params: { confirm_name: "fleet" }
    expect(response).to redirect_to(tenant_path("fleet"))
    expect(flash[:notice]).to start_with("Tenant fleet is cleared")
    get tenant_path("fleet")
    expect(response).to have_http_status(:not_found) # the row went
    post delete_tenant_path("fleet"), params: { confirm_name: "fleet" }
    expect(response).to redirect_to(tenants_path)
    expect(flash[:alert]).to eq("There is no new tenant fleet: only a new tenant has a network to assign or delete.")
    post "/tenants/#{'x' * 300}/delete", params: { confirm_name: "x" } # never a tenant's name: no route
    expect(response).to have_http_status(:not_found)
  end

  it "offers a VM on its mapped tenant's network a move into that tenant's own root (TENANT-MOVE)" do
    vm = Instance.create!(tenant: "legacy/fleet", name: "api", address: "module.api", in_git: true, in_state: true, network: "tenant", dns_name: "api-vm.hostilecity.net")
    get instance_path(vm, tab: "settings")
    expect(page.at_css("#move").text).to include("Powered off: start it first")
  end
end

require "rails_helper"

# The Access tab's add-rule drawers in the browser (ACCESS-V3; mockups access-v3-add-*.html): a modal dialog with focus
# inside, Escape giving focus back to the button that opened it, presets that fill the port, a search over the sources,
# and "What changes" following the form.
RSpec.describe "Access drawers", type: :system do
  let!(:shadetree) { new_tenant!("shadetree", posture: "protected", subnet: "10.27.192.0/28", interface_identifier: "opt9") }
  let!(:stg) { Instance.create!(tenant: "legacy/shadetree", name: "stg-shadetree", address: "module.stg-shadetree", in_git: true, in_state: true, network: "tenant", dns_name: "stg-shadetree-vm.hostilecity.net") }
  let!(:lb) { Instance.create!(tenant: "legacy/platform", name: "lb", address: "module.lb", in_git: true, in_state: true, network: "protected", dns_name: "lb-vm.hostilecity.net") }

  def focused = page.evaluate_script("document.activeElement.id || document.activeElement.name")

  before do
    operator = create(:operator)
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "c" * 40, merged_at: Time.current, **ChangeRequest.requested_by(operator),
                          files: [ { "access" => { "name" => "stg-shadetree", "state" => { "network" => "tenant", "tenant" => "shadetree", "host" => "stg-shadetree-vm.hostilecity.net",
                                                                                            "exposures" => { "web" => { "ports" => [ "443" ], "protocol" => "TCP" } }, "grants" => [], "egress" => [] } } } ])
    OpnsenseAlias.create!(name: "github_meta", alias_type: "urltable", seen_at: 1.minute.ago)
    sign_in_in_browser
    visit instance_path(stg, tab: "access")
  end

  it "opens Add inbound rule as a modal, fills a preset in, follows the form, and closes back to its button" do
    click_on "Add inbound rule"
    expect(page).to have_css("dialog#add_inbound_drawer[open]")
    expect(page.evaluate_script("document.querySelector('dialog').matches(':modal')")).to be(true)
    expect(focused).to eq("inbound_preset_https")
    expect(find_field("Name").value).to eq("web") # 443/tcp is exposed already, as web
    expect(page).to have_css("[data-access-rule-target=exposeLine][hidden]", visible: :all)

    find("label", text: "Postgres").click
    expect(find_field("Ports").value).to eq("5432")
    expect(find_field("Name").value).to eq("postgres")
    expect(page).to have_css("[data-access-rule-target=exposeLine]", text: "Expose postgres 5432/tcp on stg-shadetree")

    fill_in "Search sources", with: "lb"
    expect(page).to have_css(".pick-opt", text: "lb")
    expect(page).to have_no_css(".pick-opt", text: "Public /24")
    find("label.pick-opt", text: "lb").click
    expect(page).to have_css("[data-access-rule-target=sourceName]", text: "lb")

    send_keys :escape
    expect(page).to have_no_css("dialog")
    expect(page).to have_current_path(instance_path(stg, tab: "access"))
    expect(focused).to eq("add_inbound")
  end

  it "switches Add outbound rule between an alias and a VM's exposed port" do
    Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, network: "protected", dns_name: "fleet-vm.hostilecity.net")
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "c" * 40, merged_at: Time.current, **ChangeRequest.requested_by(create(:operator)),
                          files: [ { "access" => { "name" => "fleet", "state" => { "network" => "protected", "host" => "fleet-vm.hostilecity.net",
                                                                                  "exposures" => { "api" => { "ports" => [ "8080" ], "protocol" => "TCP" } }, "grants" => [], "egress" => [] } } } ])
    click_on "Add outbound rule"
    find("label.pick-opt", text: "github_meta").click
    expect(page).to have_css("[data-access-rule-target=destName]", text: "github_meta")
    find("label", text: "A VM's exposed port").click
    expect(page).to have_no_css("[data-access-rule-target=portStep]")
    find("label.pick-opt", text: "fleet · api").click
    expect(page).to have_css("[data-access-rule-target=file]", text: "access_fleet.tf")
    expect(page).to have_css("[data-access-rule-target=allowPorts]", text: "8080/tcp")
    click_on "Cancel"
    expect(page).to have_no_css("dialog")
    expect(focused).to eq("add_outbound")
  end
end

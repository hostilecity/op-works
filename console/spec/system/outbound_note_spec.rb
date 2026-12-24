require "rails_helper"

# The note of an outbound rule in the browser (FR-6.5): an alias fills it with its description, never over a typed one.
RSpec.describe "Outbound rule's note", type: :system do
  before do
    new_tenant!("shop", posture: "protected", subnet: "10.27.192.0/28", interface_identifier: "opt9")
    { "Mail" => "Mail provider", "Maps" => "Map tiles <b>& routes</b>", "Zone" => nil }.each { |name, description| OpnsenseAlias.create!(name:, description:, alias_type: "host", seen_at: 1.minute.ago) }
    sign_in_in_browser
    visit tenant_path("shop", tab: "access", drawer: "outbound")
  end

  def choose_alias(name) = find("label.pick-opt", text: /\A#{name}\b/).click

  def type(text) = fill_in("tenant_access_request_reason", with: text)

  def note = find_by_id("tenant_access_request_reason").value

  it "follows the alias while it is empty or as an alias filled it" do
    expect(note).to eq("")
    choose_alias("Mail")
    expect(note).to eq("Mail provider")
    choose_alias("Maps")
    expect(note).to eq("Map tiles <b>& routes</b>")
    choose_alias("Zone") # it has none
    expect(note).to eq("")
    choose_alias("Mail")
    expect(note).to eq("Mail provider")
    find("label", text: "An instance's exposed port").click # no alias's any more
    expect(note).to eq("")
    find("label", text: "OPNsense alias").click
    choose_alias("Mail")
    expect(note).to eq("Mail provider")
  end

  it "never changes one that was typed, before or after" do
    type "Receipts"
    choose_alias("Mail")
    expect(note).to eq("Receipts")
    find("label", text: "An instance's exposed port").click
    find("label", text: "OPNsense alias").click
    expect(note).to eq("Receipts")
    type ""
    choose_alias("Maps")
    type "Map tiles, for the shop"
    choose_alias("Mail")
    expect(note).to eq("Map tiles, for the shop")
  end

  it "leaves one that was cleared, until another alias is chosen" do
    choose_alias("Mail")
    type ""
    find("label", text: "An instance's exposed port").click
    find("label", text: "OPNsense alias").click
    choose_alias("Mail")
    expect(note).to eq("")
    choose_alias("Maps")
    expect(note).to eq("Map tiles <b>& routes</b>")
  end

  it "goes on from a refused form, and is sent as it shows" do
    choose_alias("Mail")
    fill_in "Ports", with: "none"
    find(".drawer-foot button[type=submit]").click
    expect(page).to have_css("#add_outbound_drawer [role=alert]")
    expect(note).to eq("Mail provider")
    choose_alias("Maps")
    expect(note).to eq("Map tiles <b>& routes</b>")
    fill_in "Ports", with: "443"
    find(".drawer-foot button[type=submit]").click
    expect(page).to have_no_css("#add_outbound_drawer")
    expect(ChangeRequest.last.files.first.dig("tenant_access", "state", "egress").sole).to include("alias" => "Maps", "reason" => "Map tiles <b>& routes</b>")
  end
end

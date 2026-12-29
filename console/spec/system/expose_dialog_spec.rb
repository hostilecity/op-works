require "rails_helper"

# Expose a port (ACCESS-PORTS; owner, 2026-12-29): Name, Ports and Protocol are Custom's alone, and show only with it (expose_controller.js).
RSpec.describe "The Expose a port dialog", type: :system do
  let(:web) { placed_vm!("shop", "web-1") }

  before do
    new_tenant!("shop", root_written: true, vlan_id: 2701, subnet: "10.27.192.0/28", interface_identifier: "opt3")
    sign_in_in_browser
  end

  def choose_preset(key) = find("#expose_preset_#{key}", visible: :all).find(:xpath, "..").click

  def focused = page.evaluate_script("document.activeElement.id")

  def expose = find("#expose_dialog").click_button("Expose")

  [ 1400, 390 ].each do |width|
    it "shows the fields for Custom alone, cleared, with Name focused, #{width} wide" do
      page.driver.browser.resize(width:, height: 800)
      visit instance_path(web, dialog: "expose")
      expect(page).to have_no_field("Name").and have_no_field("Ports").and have_no_field("Protocol")
      choose_preset("custom")
      expect(page).to have_field("Name", with: "").and have_field("Ports", with: "").and have_select("Protocol", selected: "TCP")
      expect(focused).to eq("expose_request_name")
      expect(accessibility_problems).to eq([])
      fill_in "Name", with: "Bad name"
      select "UDP", from: "Protocol"
      choose_preset("ssh")
      expect(page).to have_no_field("Name")
      choose_preset("custom")
      expect(page).to have_field("Name", with: "").and have_select("Protocol", selected: "TCP")
    end
  end

  it "exposes a preset, whatever was typed for Custom and refused before, and can't be tabbed into what is hidden" do
    visit instance_path(web, dialog: "expose")
    choose_preset("custom")
    fill_in "Name", with: "Bad name"
    expose
    expect(page).to have_css(".field-error", text: "Use lowercase letters").and have_css(".field-error", text: "Enter a port")
    choose_preset("https")
    expect(page).to have_no_css(".field-error", visible: :all)
    find("#expose_preset_https", visible: :all).send_keys(:tab)
    expect(page.evaluate_script("document.activeElement.textContent")).to eq("Cancel")
    expose
    expect(page).to have_text("Exposed https on web-1")
    expect(web.port_exposures.map(&:label)).to eq([ "443/tcp" ])
  end

  it "shows them at once where only Custom is free, and again with what was typed when that is refused" do
    exposed!(web, "https", "443")
    exposed!(web, "ssh", "22")
    visit instance_path(web, dialog: "expose")
    expect(page).to have_checked_field("expose_preset_custom", visible: :all).and have_field("Name", with: "")
    expose
    expect(page).to have_css(".field-error", text: "Enter a name")
    fill_in "Name", with: "ssh"
    fill_in "Ports", with: "2222"
    select "UDP", from: "Protocol"
    expose
    expect(page).to have_css("#expose_dialog [role=alert]", text: "Name is exposed already on this instance")
    expect(page).to have_field("Name", with: "ssh").and have_field("Ports", with: "2222").and have_select("Protocol", selected: "UDP")
    fill_in "Name", with: "ssh-2"
    expose
    expect(page).to have_text("Exposed ssh-2 on web-1")
  end
end

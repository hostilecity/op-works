require "rails_helper"

# Add outbound rule's aliases in the browser (FR-6.5): suggested as he types, kept as chips, by hand and by keyboard.
RSpec.describe "Outbound rules' aliases", type: :system do
  let!(:shop) { new_tenant!("shop", posture: "protected", subnet: "10.27.192.0/28", interface_identifier: "opt9") }

  before do
    { "Errors" => "Error reports", "Mail" => "Mail provider", "Maps" => "Tiles <b>& routes</b>", "Zone" => nil }.each { |name, description| OpnsenseAlias.create!(name:, description:, alias_type: "host", seen_at: 1.minute.ago) }
    tenant_file!("shop", { "egress" => [ { "id" => "e000001", "alias" => "Zone", "ports" => "587", "protocol" => "TCP" } ] })
    sign_in_in_browser
    visit tenant_path("shop", tab: "access", drawer: "outbound")
  end

  def field = find_by_id("outbound_alias_search")

  def chips = all(".ap-chip span").map(&:text)

  def shown = all("#outbound_alias_options [role=option]").map { _1["data-value"] }

  def active = page.evaluate_script("document.getElementById(document.activeElement.getAttribute('aria-activedescendant'))?.dataset.value")

  def focused = page.evaluate_script("document.activeElement.id")

  def sent = page.evaluate_script("new FormData(document.querySelector('.drawer-form')).getAll('tenant_access_request[aliases][]')")

  # A press beside the list closes it, and moves nothing below it.
  def close_list
    at = -> { page.evaluate_script("document.querySelector('.presets').getBoundingClientRect().top") }
    before = at.call
    find("#add_outbound_drawer h2").click
    expect(page).to have_no_css("#outbound_alias_options")
    expect(at.call).to eq(before)
  end

  def take_off(name) = find("button[aria-label='Remove #{name}']").click

  def submit = find(".drawer-foot button[type=submit]")

  def press(*keys) = keys.each { page.driver.browser.keyboard.type(_1) }

  it "searches names and descriptions, and adds and takes off by keyboard, without sending the form or closing the drawer" do
    expect(page).to have_no_css("#outbound_alias_options")
    field.click
    expect(shown).to eq(%w[Errors Mail Maps Zone])
    press("rout")
    expect([ shown, active, find("#outbound_alias_options mark").text ]).to eq([ %w[Maps], "Maps", "rout" ])
    press(:enter)
    expect([ chips, field.value, shown.size, focused ]).to eq([ %w[Maps], "", 4, "outbound_alias_search" ])
    press(:down, :enter)
    expect([ chips, sent ]).to eq([ %w[Maps Zone], %w[Maps Zone] ])
    press(:enter) # the same one again takes it off
    press(:down, :enter)
    expect(chips).to eq(%w[Maps Errors])
    expect(page).to have_css("[role=option][aria-selected=true]", count: 2)
    press("nothing like it")
    expect(page).to have_css("[role=status]", text: "No alias matches")
    press(:enter)
    expect(chips).to eq(%w[Maps Errors])
    press(:escape)
    expect([ field["aria-expanded"], page.has_no_css?("#outbound_alias_options") ]).to eq([ "false", true ])
    expect(page).to have_css("#add_outbound_drawer")
    field.set("")
    press(:backspace)
    expect([ chips, sent ]).to eq([ %w[Maps], %w[Maps] ])
    take_off "Maps"
    expect([ chips, sent, focused ]).to eq([ [], [], "outbound_alias_search" ])
    press(:enter)
    expect(ChangeRequest.pending).to be_empty
  end

  it "says why one can't be chosen on the port, and how many rules the button adds" do
    label = submit.text
    field.click
    find("[role=option]", text: "Zone").click
    expect(submit.text).to eq(label)
    find("[role=option]", text: "Mail").click
    expect(submit.text).to eq("Add 2 rules")
    close_list
    find(".preset", text: "SMTP").click
    expect(page).to have_css(".ap-clash", text: "Allowed on 587 already: Zone")
    expect(all(".ap-chip.bad").map(&:text)).to eq(%w[Zone])
    take_off "Zone"
    expect(page).to have_no_css(".ap-clash")
    field.click
    find("[role=option][aria-disabled=true]", text: "Allowed on 587 already").click
    expect(chips).to eq(%w[Mail])
    fill_in "Port", with: "443"
    field.click
    expect(page).to have_no_css("[role=option][aria-disabled]")
    find("[role=option]", text: "Zone").click
    close_list
    find("label", text: "An instance's exposed port").click
    expect([ submit.text, page.has_field?("Note (optional)") ]).to eq([ label, true ])
    find("label", text: "OPNsense alias").click
    expect([ submit.text, chips, page.has_no_field?("Note (optional)") ]).to eq([ "Add 2 rules", %w[Mail Zone], true ])
  end

  it "adds a rule for each, keeping what was chosen when they are refused" do
    field.click
    find("[role=option]", text: "Maps").click
    find("[role=option]", text: "Zone").click
    close_list
    find(".preset", text: "SMTP").click
    submit.click
    expect(page).to have_css("#add_outbound_drawer [role=alert]", text: "Tenant shop already reaches Zone on 587/tcp")
    expect([ chips, submit.text, ChangeRequest.pending.count ]).to eq([ %w[Maps Zone], "Add 2 rules", 0 ])
    fill_in "Port", with: "443"
    submit.click
    expect(page).to have_no_css("#add_outbound_drawer")
    expect(ChangeRequest.pending.sole.files.first.dig("tenant_access", "state", "egress").map { _1.values_at("alias", "ports", "reason") })
      .to eq([ [ "Zone", "587", nil ], [ "Maps", "443", "Tiles <b>& routes</b>" ], [ "Zone", "443", nil ] ])
  end
end

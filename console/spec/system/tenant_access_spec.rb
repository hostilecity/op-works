require "rails_helper"

# A tenant's Network tab in a browser (ACCESS-PORTS, NEW-LOOK): its rows' menus and drawers, by keyboard and without script.
RSpec.describe "Tenant access", type: :system do
  before do
    sample_network!
    OpnsenseAlias.create!(name: "Sentry", alias_type: "host", seen_at: 1.minute.ago)
    exposed!(Instance.find_by!(name: "web-1"), "app")
    state = ChangeRequest.order(:id).select { _1.files.first.dig("tenant_access", "tenant") == "shop" }.last.files.first.dig("tenant_access", "state")
    tenant_file!("shop", state.except("tenant").merge("egress" => [ { "id" => "e000001", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP", "reason" => "Error reports" } ]))
    sign_in_in_browser
  end

  it "opens Edit from a row's menu by keyboard, and gives the focus back to it" do
    visit tenant_path("shop", tab: "access")
    menu = find_by_id("menu_button_r000000")
    menu.send_keys(:enter)
    click_on "Edit", exact: true
    expect(page).to have_css("#edit_rule_drawer[open]")
    page.send_keys(:escape)
    expect(page).to have_no_css("#edit_rule_drawer")
    expect(page.evaluate_script("document.activeElement.id")).to eq("menu_button_r000000")
  end

  it "asks before it removes an outbound rule, and does nothing when that is refused" do
    visit tenant_path("shop", tab: "access")
    find_by_id("menu_button_e000001").click
    before = ChangeRequest.count
    click_on "Remove"
    within("#ask_dialog") do
      expect(page).to have_css("h2", text: "Remove the rule to Sentry?")
      expect(page).to have_text("shop's instances can't reach it").and have_text("Needs approval").and have_css("button.btn-danger", text: "Remove")
    end
    page.send_keys(:escape)
    expect(page).to have_no_css("#ask_dialog[open]")
    expect(ChangeRequest.count).to eq(before)
    find_by_id("menu_button_e000001").click if page.has_no_button?("Remove", wait: 0)
    click_on "Remove"
    within("#ask_dialog") { click_on "Remove" }
    expect(page).to have_text("It needs your approval once it is ready.")
    expect(ChangeRequest.count).to eq(before + 1)
  end

  it "opens a menu and its drawer without script" do
    page.driver.browser.page.command("Emulation.setScriptExecutionDisabled", value: true)
    visit tenant_path("shop", tab: "access")
    find_by_id("menu_button_r000000").click
    click_on "Remove"
    expect(page).to have_css("dialog[open]", text: "identity")
  end

  it "fits from 320 to 2000 px, a rule being edited too" do
    held = ChangeRequest.order(:id).last.files.first.dig("tenant_access", "state")
    more = held.deep_dup.tap { |s| s["rules"].first["targets"] << { "id" => "t0000aa", "vm" => "a-long-name-for-an-instance", "port" => "metrics" } }
    more["vms"]["a-long-name-for-an-instance"] = { "host" => "a.example.net", "ports" => { "metrics" => { "ports" => %w[9100 9200:9300], "protocol" => "TCP" } } }
    ChangeRequest.create!(root: "network", title: "Edit identity's rule in shop", kind: "access", state: "waiting_for_approval", pr_number: 74, head_sha: "b" * 40, files: [ { "tenant_access" => { "tenant" => "shop", "state" => more } } ],
                          **ChangeRequest.requested_by(Operator.find_by!(email: "operator@example.com")))
    visit tenant_path("shop", tab: "access")
    expect(page).to have_css(".tn", text: "adding")
    expect_to_fit
  end
end

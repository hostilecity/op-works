require "rails_helper"

# The form that puts an app online, in a browser (ONLINE-ONE-CHANGE): what has to be allowed follows the tunnel and the port without
# losing what was typed, the sign-in's fields show with it, and a change comes of it. At both widths nothing leaves its place.
RSpec.describe "Putting an app online", type: :system do
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let!(:web) do
    new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt8")
    app!("payments", "web-1", num_cpus: 2, memory_mb: 4096, disk_gb: 40)
  end

  # A picture for the pull request, when asked for (PICTURES, a folder).
  def picture(name)
    return unless (folder = ENV["PICTURES"])

    { 1400 => 1150, 390 => 1250 }.each do |width, height|
      page.driver.browser.resize(width:, height:)
      page.save_screenshot(File.join(folder, "#{name}-#{width}.png"))
    end
    page.driver.browser.resize(width: 1400, height: 900)
  end

  before do
    StoredCatalog.record!(catalog:, commit_sha: "a" * 40)
    cloudflare_for_apps!
    state_bucket!
    allow_list!
    new_tenant!("edge", posture: "public", root_written: true, interface_identifier: "opt9")
    tunnel_on!(app!("edge", "edge-1"), name: "edge")
    %w[Cloudflare Debian].each { OpnsenseAlias.create!(name: _1, alias_type: "host", seen_at: Time.current) }
    sign_in_in_browser
  end

  it "follows what is chosen, keeps what was typed, and opens the change" do
    visit instance_path(web)
    picture("start")
    click_link "Put online"
    within("#online_dialog") do
      fill_in "Hostname", with: "shop"
      expect(page).to have_css("#reach_part h3", text: "What edge can't reach yet").and have_text("Where shop.example.net leads").or have_text("Where the hostname leads")
      expect(page).to have_no_field("Name of the new list").and have_text("Its certificate must be for shop.example.net")
      select "HTTP", from: "Origin"
      expect(page).to have_no_text("Its certificate must be for")
      select "HTTPS, verifying the origin's certificate", from: "Origin"
    end
    picture("existing")
    expect(accessibility_problems).to be_empty
    within("#online_dialog") do
      select "A new one, on web-1", from: "Tunnel"
      expect(page).to have_css("#reach_part h3", text: "What payments can't reach yet").and have_text("Cloudflare's API")
      expect(find_field("Hostname").value).to eq("shop")
      choose "None"
      expect(page).to have_no_field("Asked again after")
    end
    picture("new-open")
    within("#online_dialog") do
      choose "By email"
      select "New list…", from: "Who can sign in"
      fill_in "Name of the new list", with: "team"
      fill_in "Its first address", with: "jane@example.com"
      select "edge, on edge-1", from: "Tunnel"
      expect(page).to have_text("Where shop.example.net leads")
      fill_in "Port on web-1", with: "8443"
      find_field("Hostname").click
      expect(page).to have_css("#reach .rc-a", text: "web-1 8443")
      uncheck "web-1"
      expect(page).to have_text("Without it the hostname leads nowhere.")
      check "web-1"
      fill_in "Port on web-1", with: "9443"
      find_field("Hostname").click
      expect(page).to have_css("#reach .rc-a", text: "web-1 9443")
    end
    picture("new-list")
    expect(accessibility_problems).to be_empty
    click_button "Put online"
    expect(page).to have_css("h1", text: "Put shop.example.net online")
    change = ChangeRequest.order(:id).last
    expect(change.online).to include("port" => 9443, "sign_in" => { "allow" => "team", "session" => "24h" })
    expect(change.reach_rules.size).to eq(1)
  end

  it "has the reason in the button's place only for the tunnel that it is about" do
    ChangeRequest.new(root: "network", kind: "access", title: "x", state: "waiting_for_approval", files: [ { "tenant_access" => { "tenant" => "payments", "state" => { "tenant" => "payments", "vms" => {}, "rules" => [], "egress" => [] } } } ],
                      target_path: Generated::TenantAccessFile.path_for("payments"), **ChangeRequest.requested_by(Operator.last)).save!(validate: false)
    app!("payments", "jobs-1").then { tunnel_on!(_1, name: "payments") }
    visit instance_path(web, dialog: "online")
    expect(page).to have_button("Put online").and have_no_text("What payments can't reach yet")
    select "edge, on edge-1", from: "Tunnel"
    expect(page).to have_text("Another change to payments's rules isn't done yet.").and have_no_button("Put online")
    select "payments, on jobs-1", from: "Tunnel"
    expect(page).to have_button("Put online").and have_no_text("isn't done yet")
  end

  it "asks how people sign in where email can't be chosen" do
    cloudflare_for_apps!(missing: true)
    visit instance_path(web, dialog: "online")
    picture("no-access")
    fill_in "Hostname", with: "shop"
    click_button "Put online"
    expect(page).to have_text("Choose how people sign in")
    expect(ChangeRequest.where(state: "proposing")).to be_empty
    choose "None"
    click_button "Put online"
    expect(page).to have_css("h1", text: "Put shop.example.net online")
  end

  it "says that a hostname moves from another tunnel" do
    Integration.for("cloudflare").then { |found| found.update_columns(check_results: found.check_results.each { _1["zone"]&.merge!("tunneled" => { "shop.example.net" => "x.cfargotunnel.com" }) }) }
    visit instance_path(web, dialog: "online")
    fill_in "Hostname", with: "shop"
    expect(page).to have_text("Goes through another tunnel today. This change moves it.")
    fill_in "Hostname", with: "docs"
    expect(page).to have_no_text("Goes through another tunnel today.")
  end
end

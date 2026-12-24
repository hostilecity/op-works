require "rails_helper"

# A tenant's page in a browser (NEW-LOOK; mockup tenant-page-v3.html).
RSpec.describe "Tenant page", type: :system do
  before do
    sample_network!
    sign_in_in_browser
  end

  it "opens a neighbour from Connections, an instance from its row, and Delete from its menu" do
    visit tenant_path("shop")
    within("#reaches") { click_on "payments" }
    expect(page).to have_css("h1", text: "payments")
    find(".tn .hit[aria-label='Open ledger-db']").click
    expect(page).to have_css("h1", text: "ledger-db")
    visit tenant_path("shop")
    find(".top .mr summary").click
    click_on "Delete tenant"
    expect(page).to have_css(".tabs [aria-current]", text: "Settings")
    expect(page).to have_css("#delete_heading", text: "Delete tenant shop")
  end

  it "opens a rule's drawer over the page, and closes it" do
    visit tenant_path("shop", tab: "access")
    click_on "Add outbound rule"
    expect(page).to have_css("dialog[open]")
    expect(page).to have_no_css(".tl dialog")
    page.driver.browser.keyboard.type(:Escape)
    expect(page).to have_no_css("dialog[open]")
    expect(page).to have_css(".tabs [aria-current]", text: "Access")
  end

  it "fits from 320 to 2000 px on every tab" do
    long = overview_tenant!("a-long-name-for-a-tenant", posture: "protected")
    inbound!("shop", "web-1", %w[443 8443 9443 10443], [ "tenant", long.key ], [ "tenant", "identity" ])
    [ 320, 390, 768, 1024, 2000 ].product(TenantPage::TABS.keys).each do |width, tab|
      page.current_window.resize_to(width, 900)
      visit tenant_path("shop", tab:)
      expect(page).to have_css("#connections_heading")
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= width, "#{tab} at #{width} px"
    end
  end
end

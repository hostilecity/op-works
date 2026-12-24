require "rails_helper"

# An instance's page in a browser (NEW-LOOK; mockup instance-page-v3.html).
RSpec.describe "Instance page", type: :system do
  before do
    sample_network!
    inbound!("shop", "db-1", "5432", [ "tenant", "payments" ])
    sign_in_in_browser
  end

  let(:db) { Instance.find_by!(name: "db-1") }

  it "opens each part of its health from its row, and its menu's Refresh keeps the tab" do
    db.update!(drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ])
    visit instance_path(db)
    find("#health_configuration .hit").click
    expect(page).to have_current_path(/#drift_heading\z/, url: true)
    find("#health_disks .hit").click
    expect(page).to have_css(".tabs [aria-current]", text: "Disks")
    find(".top .mr summary").click
    click_on "Refresh"
    expect(page).to have_css(".tabs [aria-current]", text: "Disks")
    expect(Run.where(job_type: "plan", root: "shop")).to exist
  end

  it "gives focus back to a port's menu when its Remove dialog is closed" do
    exposed!(db, "https", "443")
    visit instance_path(db)
    find("#port-https .mr summary").click
    click_on "Remove"
    expect(page).to have_css("#unexpose_dialog[open]")
    page.driver.browser.keyboard.type(:Escape)
    expect(page).to have_no_css("#unexpose_dialog")
    expect(page.evaluate_script("document.activeElement.id")).to eq("port_menu_https")
  end

  it "copies the address, and says so" do
    visit instance_path(db)
    page.execute_script("Object.defineProperty(navigator, 'clipboard', { value: { writeText: async (text) => { window.copied = text } }, configurable: true })")
    page.execute_script("document.querySelector('.cp').hidden = false") # the test's address isn't one the browser trusts with a clipboard
    find(".cp").click
    expect(page).to have_css("[data-copy-target=said]", text: "Copied", visible: :all)
    expect(page.evaluate_script("window.copied")).to eq("db-1.example.net")
  end

  it "fits from 320 to 2000 px, its tabs, with counts, scrolling sideways on a phone" do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.for(db).update!(state: "generated", services: { "docker" => {}, "postgres" => {} })
    SizeSample.where(name: "db-1").update_all("bytes = capacity * 0.9")
    [ 320, 390, 768, 1024, 2000 ].each do |width|
      page.current_window.resize_to(width, 900)
      visit instance_path(db)
      expect(page).to have_css(".tabs em", count: 2)
      expect(page.evaluate_script("Math.max(0, ...[...document.querySelectorAll('.tl *')].filter(e => !e.closest('.tabs')).map(e => e.getBoundingClientRect().right))")).to be <= width
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= width
    end
  end
end

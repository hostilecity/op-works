require "rails_helper"

# Rename's dialog in the browser (INSTANCE-RENAME; mockup settings-rename-dialogs.html): the DNS name follows the name until
# it is edited, what it does shows once something changes, and Rename is off until then.
RSpec.describe "Rename", type: :system do
  let!(:instance) do
    new_tenant!("shop", root_written: true)
    rename_instance!
  end

  before do
    vm_access!
    services!("shop", "edge-1", tunnel_services(route("app.example.net", "web-1")))
    sign_in_in_browser
  end

  def lines = [ "web-1 keeps running", "is interrupted briefly", "stops working right away" ].select { page.has_text?(_1, wait: 0) }.size

  it "follows the name, shows what it does, and opens the change" do
    visit instance_path(instance, tab: "settings")
    within("#rename") { click_on "Rename" }
    within("#rename_dialog") do
      expect(page).to have_button("Rename", disabled: true)
      expect(lines).to eq(0)
      expect(page.evaluate_script("document.activeElement.id")).to eq("rename_request_name")
      fill_in "Name", with: "shop-1"
      expect(page).to have_field("DNS name", with: "shop-1-vm")
      expect(page).to have_button("Rename", disabled: false)
      expect(lines).to eq(3)
      fill_in "Name", with: "web-1"
      expect(page).to have_field("DNS name", with: "web-1-vm")
      expect(page).to have_button("Rename", disabled: true)

      fill_in "DNS name", with: "store"
      fill_in "Name", with: "shop-1"
      expect(page).to have_field("DNS name", with: "store") # edited: it no longer follows
      fill_in "DNS name", with: "web-1-vm" # today's: nothing stops working
      expect(page).to have_button("Rename", disabled: false)
      expect(lines).to eq(1)
      click_on "Rename"
    end
    expect(page).to have_css("h1", text: "Rename web-1 to shop-1")
    expect(ChangeRequest.find_by!(kind: "rename")).to have_attributes(instance_name: "shop-1", dns_to: "web-1-vm.example.net") # edited to today's, so it stays
  end

  it "keeps a refused form's DNS name as it was typed" do
    rename_instance!("db-1", values: rename_values("db-1", "volumes" => [], "mac_address" => "00:50:56:00:00:09"))
    visit instance_path(instance, tab: "settings", dialog: "rename")
    within("#rename_dialog") do
      fill_in "DNS name", with: "store"
      fill_in "Name", with: "db-1"
      click_on "Rename"
      expect(page).to have_text("db-1 is already an instance in shop")
      fill_in "Name", with: "shop-1"
      expect(page).to have_field("DNS name", with: "store")
      click_on "Cancel"
    end
    expect(page).to have_no_css("#rename_dialog")
  end

  it "stays off after a live refresh while nothing is changed" do
    visit instance_path(instance, tab: "settings", dialog: "rename")
    expect(page).to have_css("#rename_dialog[open] button[disabled]", text: "Rename")
    instance.update!(num_cpus: 7)
    page.execute_script("Turbo.session.refresh(document.baseURI)")
    expect(page).to have_css(".facts dd", text: "7 vCPU")
    expect(page).to have_css("#rename_dialog[open] button[disabled]", text: "Rename")
    fill_in "Name", with: "shop-1"
    expect(page).to have_button("Rename", disabled: false)
  end
end

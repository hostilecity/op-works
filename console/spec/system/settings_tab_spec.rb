require "rails_helper"

# An instance's Settings tab in the browser (SETTINGS-TAB, NEW-LOOK): how it is laid out, and its dialogs (mockups
# settings-tab*.html): Resize's custom fields only for Custom, a refused form's dialog again, and Retire's button on once
# the name is typed, each closing to its line.
RSpec.describe "Settings tab", type: :system do
  describe "as it is laid out" do
    let!(:instance) do
      name = "an-instance-with-a-name-as-long-as-may-be"[0, 40]
      Instance.create!(tenant: "legacy/fleet", name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40, guest_id: "debian11_64Guest",
                       dns_name: "#{name}-vm.a-long-zone.example.net", observed_at: Time.current)
    end

    before do
      sign_in_in_browser
      visit instance_path(instance, tab: "settings")
    end

    it "fits from 320 to 2000 px, with Retire below the rest" do
      expect(page).to have_css(".settings .setting", count: 6)
      expect_to_fit
      tops = page.evaluate_script("[...document.querySelectorAll('.settings .setting')].map((each) => [each.id, each.getBoundingClientRect().top])").sort_by(&:last)
      expect(tops.last.first).to eq("retire")
    end

    it "keeps its details closed until asked for" do
      expect(page).to have_no_text("debian11_64Guest")
      find("#instance_details summary").click
      expect(page).to have_text("debian11_64Guest")
    end
  end

  describe "its dialogs" do
    let(:values) do
      { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.com", "disk_label" => "disk0", "network" => "public" }
    end
    let!(:instance) do
      Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on",
                       disk_count: 1, file_values: values, observed_at: Time.current)
    end

    before do
      InstanceType.create!(name: "Medium", vcpus: 2, memory_gb: 4, disk_gb: 40)
      HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
      sign_in_in_browser
    end

    it "resizes: the fields only for Custom, 80% asked about in the dialog, then the change" do
      visit instance_path(instance, tab: "settings")
      within("#resize") { click_on "Resize" }
      within("#resize_dialog") do
        expect(page).to have_no_field("resize_request_memory_gb")
        expect(page.evaluate_script("document.activeElement.checked")).to be(true) # on the size it has
        choose "Custom"
        fill_in "resize_request_vcpus", with: "0"
        choose "Medium"
        expect(page).to have_no_field("resize_request_vcpus")
        click_on "Resize" # the 0 left in a hidden field doesn't hold it
        expect(page).to have_text("That is the size it has: choose a different size.")
        choose "Custom"
        fill_in "resize_request_vcpus", with: "3"
        fill_in "Memory, GB", with: "30"
        click_on "Resize"
        expect(page).to have_text("The host would use 30 of 32 GB memory.")
        check "Resize anyway"
        click_on "Resize"
      end
      expect(page).to have_css("h1")
      expect(page).to have_no_css("#resize_dialog")
      change = ChangeRequest.find_by!(kind: "resize")
      expect(page).to have_current_path(change_request_path(change))
      expect(change.files.sole["write"]).to include("num_cpus" => 3, "memory_mb" => 30_720)
    end

    it "says why a protected instance can't shrink, where it can be read" do
      small = InstanceType.create!(name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 20)
      instance.update!(protected: true)
      visit instance_path(instance, tab: "settings", dialog: "resize")
      page.execute_script("const small = document.querySelector('input[value=\"#{small.id}\"]'); small.disabled = false; small.checked = true") # as a page from before it was protected
      within("#resize_dialog") do
        click_on "Resize"
        expect(page).to have_css("[role=alert]", text: "vCPU can't shrink: db-1 is protected", visible: :visible)
        expect(page).to have_checked_field("Medium")
      end
    end

    it "keeps Retire off until the name is typed, and closes back to its line with the keyboard" do
      visit instance_path(instance, tab: "settings")
      within("#retire") { click_on "Retire" }
      within("#retire_dialog") do
        expect(page).to have_button("Retire", disabled: true)
        fill_in "Type db-1 to confirm", with: "db-1"
        expect(page).to have_button("Retire", disabled: false)
        find_field("Type db-1 to confirm").send_keys(:escape)
      end
      expect(page).to have_no_css("#retire_dialog")
      expect(page).to have_current_path(instance_path(instance, tab: "settings"), ignore_query: false)
      expect(page.evaluate_script("document.activeElement.id")).to eq("retire_open")
      expect(ChangeRequest.where(kind: "retire")).to be_empty
    end
  end
end

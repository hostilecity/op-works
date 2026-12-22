require "rails_helper"

# The Settings tab's Move in the browser (TENANT-MOVE, SETTINGS-TAB; mockups settings-tab*.html): its dialog with what
# changes, the select opening it again for the tenant picked, the button on once the name is typed; refused; and in
# progress, linking to the change.
RSpec.describe "Move to another tenant", type: :system do
  let(:values) do
    { "name" => "sandbox", "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "hostilecity.net",
      "disk_label" => "Hard disk 1", "fleet_agent" => false }
  end
  let!(:sandbox) do
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, ipv4: "10.28.0.22", dns_name: "sandbox-vm.hostilecity.net",
                     network: "public", power_state: "on", file_values: values, observed_at: Time.current, disk_count: 1, num_cpus: 1, memory_mb: 2048, disk_gb: 20)
  end

  before do
    new_tenant!("ci", posture: "protected", interface_identifier: "opt9", root_written: true)
    new_tenant!("web", posture: "public", interface_identifier: "opt10", root_written: true)
    sign_in_in_browser
  end

  it "offers the move with its warnings, follows the tenant picked, and opens the change once the name is typed" do
    visit instance_path(sandbox, tab: "settings")
    within("section#move") { click_on "Move" }
    within("dialog#move_dialog") do
      expect(page).to have_select("Tenant", selected: "ci · protected · 13 addresses left")
      expect(page).to have_text("Its address changes from 10.28.0.22, and it restarts once.")
      expect(page).to have_text("ci has no web access out until you add a rule.")
      select("web · public · 13 addresses left", from: "Tenant")
      expect(page).to have_text("Other changes in fleet (Legacy) and web, and access changes in every tenant, wait until the move is done.")
      expect(page).to have_no_text("no web access out")
      expect(page).to have_button("Move", disabled: true)
      fill_in "Type sandbox to confirm", with: "sandbox"
      click_on "Move"
    end
    change = ChangeRequest.find_by!(kind: "move")
    expect(page).to have_current_path(change_request_path(change))
    expect(change.root).to eq("web")

    visit instance_path(sandbox, tab: "settings")
    within("section#move") do
      expect(page).to have_text("Moving to web… getting ready")
      click_on "Details"
    end
    expect(page).to have_current_path(change_request_path(change))
  end

  it "says why it can't move, in place of the button" do
    sandbox.update!(power_state: "off")
    visit instance_path(sandbox, tab: "settings")
    within("section#move") do
      expect(page).to have_text("Powered off: start it first")
      expect(page).to have_no_link("Move")
    end
  end
end

require "rails_helper"

# The Settings tab's Move to another tenant in the browser (TENANT-MOVE; mockup instance-move.html): offered with its
# warnings, the select reloading the section for the tenant picked, the button on once the name is typed; refused; and in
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
    within("section#move") do
      expect(page).to have_select("Target tenant", selected: "ci: protected, #{Tenant.find_by(key: 'ci').cidr}, 13 addresses left")
      expect(page).to have_text("Its address changes from 10.28.0.22.")
      select("web: public, #{Tenant.find_by(key: 'web').cidr}, 13 addresses left", from: "Target tenant")
      expect(page).to have_text("move its card to t_web")
      expect(page).to have_button("Open pull request", disabled: true)
      fill_in "Type sandbox to confirm", with: "sandbox"
      click_on "Open pull request"
    end
    change = ChangeRequest.find_by!(kind: "move")
    expect(page).to have_current_path(change_request_path(change))
    expect(change.root).to eq("web")

    visit instance_path(sandbox, tab: "settings")
    within("section#move") do
      expect(page).to have_text("A move into tenant web is open")
      click_on "Change ##{change.id}"
    end
    expect(page).to have_current_path(change_request_path(change))
  end

  it "says why it can't move, in place of the form" do
    sandbox.update!(power_state: "off")
    visit instance_path(sandbox, tab: "settings")
    within("section#move") do
      expect(page).to have_text("sandbox is powered off: start it first, since the move waits for its new address.")
      expect(page).to have_no_button("Open pull request")
    end
  end
end

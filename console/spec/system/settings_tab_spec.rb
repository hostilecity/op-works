require "rails_helper"

# An instance's Settings tab in the browser (SETTINGS-TAB, NEW-LOOK): it fits at every width, its details open by hand and
# what removes the instance is apart from the rest.
RSpec.describe "Settings tab", type: :system do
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

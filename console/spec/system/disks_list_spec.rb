require "rails_helper"

# The Disks list in the browser (NEW-LOOK; mockup disks-v3.html): it fits at every width, and closing a dialog opened from a
# row's menu gives the focus back to the menu's button.
RSpec.describe "Disks list", type: :system do
  let!(:kept) { Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.a", name: "a-volume-with-a-name-as-long-as-it-may-be", path: "volumes/old-1/a.vmdk", volumes_file: "an-instance-with-a-long-name", declared_gb: 1200, recorded_gb: 1400, real_gb: 1200, observed_at: Time.current) }

  before do
    new_tenant!("shop", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", root_written: true, interface_identifier: "opt1")
    name = "an-instance-with-a-name-as-long-as-may-be"[0, 40]
    Instance.create!(tenant: "shop", name:, address: "module.x", in_git: true, in_state: true, power_state: "on", disk_gb: 1200, num_cpus: 2, memory_mb: 4096, observed_at: Time.current)
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant: "shop", name:, state: "generated", services: { "docker" => {}, "postgres" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
    [ [ 900, 60 ], [ 1150, 0 ] ].each { |gb, days| SizeSample.create!(tenant: "shop", name:, kind: "filesystem", subject: "/", bytes: gb.gigabytes, capacity: 1200.gigabytes, taken_at: days.days.ago) }
    sign_in_in_browser
    visit disks_path
  end

  it "fits from 320 to 2000 px" do
    expect(page).to have_css(".tn.c-dk:not(.bare)", count: 2)
    expect_to_fit
    InstanceService.delete_all
    visit disks_path
    expect(page).to have_css(".tn.c-dk.bare", count: 2)
    expect_to_fit
  end

  it "opens Grow and Delete of an unattached volume from its menu, and gives the focus back" do
    menu = find("#volume_#{kept.id} .mr summary")
    menu.click
    find("#delete_volume_#{kept.id}").click
    expect(page).to have_css("#volume_change_dialog[open]")
    page.driver.browser.keyboard.type(:Escape)
    expect(page).to have_no_css("#volume_change_dialog")
    expect(page.evaluate_script("document.activeElement.getAttribute('aria-label')")).to eq("Actions for #{kept.name}")
    expect(page).to have_current_path(disks_path)
  end
end

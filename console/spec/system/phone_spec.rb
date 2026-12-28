require "rails_helper"

# A phone's own trouble (UX-CONSISTENCY): what an iPhone zooms in on, and a menu that opened off the screen.
RSpec.describe "On a phone", type: :system do
  let!(:db) do
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on", family: "debian13", observed_at: Time.current)
  end

  before do
    InstanceType.create!(name: "S", vcpus: 1, memory_gb: 2, disk_gb: 40)
    sign_in_in_browser
    page.current_window.resize_to(390, 844)
  end

  it "has no field with words under 16 px, which an iPhone zooms in on" do
    [ instances_path, disks_path, activity_path, "/activity/audit", sizes_path, service_secrets_path, ssh_keys_path, edit_integration_path("cloudflare"), edit_integration_path("vm_access"), new_tenant_path, new_vm_request_path,
      search_path(q: "db"), instance_path(db, tab: "settings", dialog: "rename") ].each do |path|
      visit path
      small = page.evaluate_script(<<~JS)
        [...document.querySelectorAll("input:not([type=hidden], [type=checkbox], [type=radio], [type=submit]), select, textarea")]
          .filter((field) => parseFloat(getComputedStyle(field).fontSize) < 16).map((field) => field.name || field.id)
      JS
      expect(small).to be_empty, "#{path}: #{small.join(', ')}"
    end
    page.current_window.resize_to(1400, 900)
    visit sizes_path
    expect(page.evaluate_script("getComputedStyle(document.querySelector('main input[type=number]')).fontSize")).to eq("14px")
  end

  it "opens an instance's menu on the screen, with a button beside it and with none" do
    [ nil, "running" ].each do |state|
      Run.create!(job_type: "reboot", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1" }, state:, started_at: Time.current, **Run.starter_columns(Operator.first)) if state
      visit instance_path(db)
      expect(page).to have_css(".top .bo", count: 0) if state
      find(".top .mr summary").click
      expect(page).to have_button("Refresh")
      box = page.evaluate_script("(({ left, right }) => ({ left, right }))(document.querySelector('.top .mr ul').getBoundingClientRect())")
      expect(box["left"]).to be >= 0
      expect(box["right"]).to be <= 390
    end
  end
end

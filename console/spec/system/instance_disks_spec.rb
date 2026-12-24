require "rails_helper"

# The Disks tab in the browser (INSTANCE-DISKS-TAB; mockups instance-disks*.html): its dialogs by keyboard and with
# JavaScript off, a form opened before the tab existed, and at 390 px the chosen tab in view and nothing wider than the page.
RSpec.describe "Disks tab", type: :system do
  let(:data) { { "name" => "data", "size_gb" => 100, "unit" => 1, "path" => "volumes/db-1/data.vmdk" } }
  let(:values) do
    { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.com", "disk_label" => "disk0", "network" => "public",
      "disk_uuid" => true, "volumes" => [ data ] }
  end
  let!(:instance) do
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on",
                     disk_count: 2, file_values: values, observed_at: Time.current)
  end
  let!(:volume) do
    Volume.create!(tenant: "legacy/fleet", address: "vsphere_virtual_disk.db-1_data", path: data["path"], name: "data", instance_name: "db-1", attached_to: "db-1", observed_at: Time.current,
                   declared_gb: 100, recorded_gb: 100, real_gb: 100)
  end

  before do
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", services: { "docker" => {}, "postgres" => { "data_volume" => "data" } }, commit_sha: "a" * 40, synced_at: Time.current)
    sign_in_in_browser
  end

  def focused = page.evaluate_script("document.activeElement.id")

  def script_off! = page.driver.browser.page.command("Emulation.setScriptExecutionDisabled", value: true)

  it "grows a volume by keyboard: into the dialog, out to its button, a refusal at its field, then the change" do
    visit instance_path(instance, tab: "disks")
    find_by_id("grow_volume_#{volume.id}").send_keys(:enter)
    expect(page).to have_css("#disk_dialog h2", text: "Grow data")
    expect(focused).to eq("volume_change_request_size_gb")
    page.send_keys(:escape)
    expect(page).to have_no_css("#disk_dialog")
    expect(page).to have_current_path(instance_path(instance, tab: "disks"), ignore_query: false)
    expect(focused).to eq("grow_volume_#{volume.id}")
    page.send_keys(:enter)
    find_by_id("volume_change_request_size_gb").send_keys("80", :enter)
    expect(page).to have_css("#volume_change_request_size_gb_error", text: "More than 100 GB: a disk can grow, never shrink")
    expect(focused).to eq("volume_change_request_size_gb")
    fill_in "New size", with: "200"
    page.send_keys(:enter)
    expect(page).to have_css("h1", text: "Grow volume data")
    expect(page).to have_current_path(change_request_path(ChangeRequest.find_by!(kind: "volume_grow")))
  end

  it "says where a volume will be mounted, as its name is typed or it is chosen" do
    visit instance_path(instance, tab: "disks", dialog: "add")
    expect(page).to have_css("#mount_path", text: "Mounted at /srv/<name>", exact_text: true)
    fill_in "Name", with: "uploads"
    expect(page).to have_css("#mount_path", text: "Mounted at /srv/uploads", exact_text: true)
    %w[cache logs].each do |name|
      Volume.create!(tenant: "legacy/fleet", address: "vsphere_virtual_disk.web-old_#{name}", path: "volumes/web-old/#{name}.vmdk", name:, volumes_file: "web-old", observed_at: Time.current,
                     declared_gb: 20, recorded_gb: 20, real_gb: 20)
    end
    visit instance_path(instance, tab: "disks", dialog: "attach")
    expect(page).to have_css("#mount_path", text: "Mounted at /srv/<name>", exact_text: true)
    select "logs · 20 GB · from web-old, retired", from: "Volume"
    expect(page).to have_css("#mount_path", text: "Mounted at /srv/logs", exact_text: true)
  end

  it "adds a volume with JavaScript off, refused and then taken" do
    script_off!
    visit instance_path(instance, tab: "disks")
    click_on "Add volume"
    within("#disk_dialog") do
      fill_in "Name", with: "data"
      fill_in "Size", with: "20"
      click_on "Add volume"
    end
    expect(page).to have_css("#volume_request_name_error", text: "db-1 already has a volume named data")
    within("#disk_dialog") do
      fill_in "Name", with: "uploads"
      click_on "Add volume"
    end
    expect(page).to have_current_path(change_request_path(ChangeRequest.find_by!(kind: "volume_add")))
  end

  it "at 390 px, opens with its tab in view, no part wider than the page, and buttons a finger can press" do
    page.current_window.resize_to(390, 844)
    visit instance_path(instance, tab: "disks")
    expect(page).to have_css("#system_disk")
    shown = page.evaluate_script(<<~JS)
      (() => { const bar = document.querySelector(".tabs").getBoundingClientRect(), tab = document.querySelector(".tabs [aria-current]").getBoundingClientRect();
               return tab.left >= bar.left && tab.right <= bar.right })()
    JS
    expect(shown).to be(true)
    expect(page.evaluate_script("window.scrollY")).to eq(0)
    expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 390
    expect(page.evaluate_script("Math.min(...[...document.querySelectorAll('.disk-cards a:is(.bo, .bs)')].map(a => a.getBoundingClientRect().height))")).to be >= 40
  end

  it "fits from 320 to 2000 px, the longest name and a change that failed on it too" do
    long = "uploads-2026"
    volume.update!(name: long, path: "volumes/db-1/#{long}.vmdk")
    ChangeRequest.create!(root: "legacy/fleet", title: "Grow", kind: "volume_grow", state: "failed", failure: "no", volume_path: volume.path,
                          files: [ { "write" => values.merge("image_ovf" => "/rails/storage/images/debian13-2026-w47.ova", "volumes" => [ data.merge("name" => long, "path" => volume.path, "size_gb" => 200) ]) } ], **ChangeRequest.requested_by(Operator.find_by!(email: "operator@example.com")))
    visit instance_path(instance, tab: "disks")
    expect(page).to have_css(".disk-card", count: 2)
    expect(page).to have_css(".setting-foot.bad", text: "The grow failed.")
    expect_to_fit
    expect(page.evaluate_script("[...new Set([...document.querySelectorAll('.disk-card-use')].map((use) => use.getBoundingClientRect().left))].length")).to eq(1) # the bars start in one line
  end

  # A form's own token is good for the address it posts to alone, so the old addresses are kept, not redirected.
  it "takes a Grow and an Add posted to Disks' addresses from before the tab, losing nothing typed" do
    allow(ActionController::Base).to receive(:allow_forgery_protection).and_return(true)
    visit disks_path
    form = lambda do |action, fields|
      token = page.evaluate_script("document.querySelector('meta[name=csrf-token]')?.content") || ""
      page.execute_script(<<~JS, action, fields, token)
        const [ action, fields, token ] = arguments
        const form = document.createElement("form"); form.method = "post"; form.action = action; form.dataset.turbo = "false"
        for (const [ name, value ] of Object.entries({ ...fields, authenticity_token: token })) { const i = document.createElement("input"); i.type = "hidden"; i.name = name; i.value = value; form.append(i) }
        document.body.append(form); form.submit()
      JS
    end
    form.("/disks/volumes", { "volume_request[action]" => "add", "volume_request[instance_id]" => instance.id, "volume_request[name]" => "data", "volume_request[size_gb]" => "20" })
    expect(page).to have_text("Nothing was done. db-1 already has a volume named data.")
    expect(page).to have_field("Name", with: "data")
    expect(page).to have_field("Size", with: "20")
    form.("/disks/volumes/#{volume.id}/grow", { "volume_change_request[size_gb]" => "200" })
    expect(page).to have_css("h1", text: "Grow volume data")
  end
end

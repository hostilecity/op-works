require "rails_helper"

# A live refresh while a dialog is open (application.js): what the person changed in it stays, with its focus and what its
# script shows; one they haven't touched follows the page; nothing typed outlives the dialog.
RSpec.describe "A live refresh while a dialog is open", type: :system do
  let(:values) do
    { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.com", "disk_label" => "disk0", "network" => "public" }
  end
  let!(:instance) do
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on",
                     disk_count: 1, file_values: values, observed_at: Time.current)
  end

  before { sign_in_in_browser }

  # What a broadcast refresh does, waited for: the page behind says what changed since.
  def refresh(size:)
    instance.update!(num_cpus: size)
    page.execute_script("Turbo.session.refresh(document.baseURI)")
    expect(page).to have_css(".facts dd", text: "#{size} vCPU")
  end

  def focused = page.evaluate_script("document.activeElement.id")

  it "keeps the name typed to retire, and its button on only for the whole name" do
    visit instance_path(instance, tab: "settings", dialog: "retire")
    field = find_field("Type db-1 to confirm")
    field.send_keys("db-")
    refresh(size: 3)
    expect([ field.value, focused ]).to eq([ "db-", field[:id] ])
    expect(page).to have_css("#retire_dialog button[disabled]", text: "Retire")
    field.send_keys("1")
    expect(page).to have_button("Retire", disabled: false)
    refresh(size: 4)
    expect(field.value).to eq("db-1")
    expect(page).to have_button("Retire", disabled: false)
    # Closed, it is gone: a refresh doesn't bring it back, and opened again it is empty.
    field.send_keys(:escape)
    refresh(size: 5)
    expect(page).to have_no_css("dialog[open]")
    within("#retire") { click_on "Retire" }
    expect(page).to have_field("Type db-1 to confirm", with: "")
    refresh(size: 6)
    expect(page).to have_css("#retire_dialog[open] button[disabled]", text: "Retire")
  end

  it "keeps the port typed for Expose, the preset chosen and what that filled in" do
    new_tenant!("shop", root_written: true, vlan_id: 2701, subnet: "10.27.192.0/28", interface_identifier: "opt3")
    web = placed_vm!("shop", "web-1")
    visit instance_path(web, dialog: "expose")
    find("#expose_preset_custom", visible: :all).find(:xpath, "..").click
    fill_in "Name", with: "metrics"
    fill_in "Ports", with: "9100"
    web.update!(num_cpus: 7, memory_mb: 4096, disk_gb: 40)
    page.execute_script("Turbo.session.refresh(document.baseURI)")
    expect(page).to have_css(".facts dd", text: "7 vCPU")
    expect(page).to have_css("#expose_dialog[open]").and have_field("Name", with: "metrics").and have_field("Ports", with: "9100")
    expect(page).to have_checked_field("expose_preset_custom", visible: :all)
    expect(focused).to eq(find_field("Ports")[:id])
  end

  it "keeps what is typed for a volume, and lets a dialog nobody touched follow the page" do
    visit instance_path(instance, tab: "disks", dialog: "add")
    field = find("dialog input[type=text]", match: :first)
    page.execute_script("document.querySelector('dialog h2').textContent = 'Old'")
    refresh(size: 3)
    expect(page).to have_no_css("dialog h2", text: "Old") # untouched: as the server has it now
    field.send_keys("logs")
    refresh(size: 4)
    expect(page).to have_css("dialog[open]")
    expect([ field.value, focused ]).to eq([ "logs", field[:id] ])
  end

  it "keeps the optional settings open, with nothing typed yet" do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    visit instance_path(instance, tab: "services", install: "postgres")
    find("dialog summary", text: "Optional settings").click
    refresh(size: 3)
    expect(page).to have_css("dialog[open] details[open] > summary", text: "Optional settings")
  end
end

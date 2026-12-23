require "rails_helper"

# Request instance in the browser (REQUEST-STEPS; mockups request-steps-*.html): the whole request with the script and with
# JavaScript off, the browser's Back, Enter, and what the script adds.
RSpec.describe "Request instance's steps", type: :system do
  let(:image) { { label: "debian13-2026-w50", ovf_path: "/rails/storage/images/debian13-2026-w50.ova" } }
  let(:operator) { Operator.find_by!(email: "operator@example.com") }

  before do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return(image)
    allow(VmRequest::Dns).to receive(:taken).and_return(nil)
    HostCapacity.create!(vcpus: 16, memory_gb: 64, disk_gb: 1000, set_by_label: "owner@example.com")
    { "S" => [ 1, 2, 40 ], "M" => [ 2, 4, 40 ], "L" => [ 4, 8, 80 ] }.each { |name, (vcpus, memory_gb, disk_gb)| InstanceType.create!(name:, vcpus:, memory_gb:, disk_gb:) }
    new_tenant!("shop", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", interface_identifier: "opt9", root_written: true)
    cloudflare_checked!("example.net")
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "c" * 40)
    Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.old_uploads", path: "volumes/web-old/uploads.vmdk", name: "uploads", volumes_file: "web-old", observed_at: Time.current, declared_gb: 20)
    sign_in_in_browser
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }
  end

  def at(step) = expect(page).to have_css(".rs-steps [aria-current=step]", text: step)

  def go_on = find_by_id("continue").click

  def script_off! = page.driver.browser.page.command("Emulation.setScriptExecutionDisabled", value: true)

  def fill_instance
    visit new_vm_request_path(tenant: "shop")
    at "Instance"
    fill_in "Name", with: "web-1"
    choose "Custom"
    fill_in "System disk", with: "500"
    choose "M" # which brings its own disk
    expect(page).to have_no_field("System disk")
    go_on
    at "Volumes"
  end

  it "goes from the tenant's page to one change, with the script" do
    fill_instance
    expect(page).to have_button("Skip")
    click_on "Add volume"
    expect(page).to have_css(".rs-row input", count: 2)
    expect(page.evaluate_script("document.activeElement.id")).to eq("volume_1_name")
    page.driver.browser.keyboard.type("shop-data")
    fill_in "volume_1_size_gb", with: "100"
    click_on "Attach"
    expect(page).to have_css(".rs-row.att", text: "uploads")
    expect(page).to have_field("volume_1_name", with: "shop-data") # what was typed came along
    go_on
    at "Services"

    expect(page).to have_css("#continue", text: "Skip")
    check "Plausible"
    expect(page).to have_css("#continue", text: "Continue")
    expect(page).to have_css("#card_docker", text: "Needed to run Plausible.")
    expect(page).to have_css("#card_docker .rs-disk", text: "System disk") # opened with it, and asked too
    check "PostgreSQL"
    expect(page).to have_css("#card_docker", text: "Needed to run PostgreSQL and Plausible.")
    uncheck "PostgreSQL"
    fill_in "services_step_q", with: "plaus"
    expect(page).to have_no_css("#card_docker")
    find_by_id("services_step_q").send_keys(:enter)
    fill_in "services_step_q", with: ""
    at "Services"
    fill_in "Public hostname", with: "stats.example.net"
    go_on
    expect(page).to have_css("#card_docker .rs-err", text: "Choose where Docker keeps its files")
    expect(page.evaluate_script("document.activeElement.id")).to eq("vm_request_services_docker_data_root_volume_system") # the first problem
    choose "vm_request_services_plausible_data_volume_row_1"
    choose "vm_request_services_docker_data_root_volume_system"
    go_on

    at "Review"
    expect(page).to have_css("#review_plausible", text: "Data on volume shop-data")
    expect(page).to have_text("Nothing is created until you approve it.")
    expect(ChangeRequest.count).to eq(0)
    click_on "Request instance"
    expect(page).to have_text("It needs your approval once it is ready.")
    expect(ChangeRequest.sole.services_file.dig("services", "plausible", "data_volume")).to eq("shop-data")

    page.go_back
    expect(page).to have_css("#request_sent", text: "web-1 was requested.")
    click_on "Open it"
    expect(page).to have_current_path(change_request_path(ChangeRequest.sole))
  end

  it "leaves a step with one Back, whatever was added on it, with what was saved" do
    fill_instance
    2.times do |i|
      click_on "Add volume"
      expect(page).to have_css(".rs-row .f", count: (i + 1) * 2)
    end
    first("button[aria-label='Remove this volume']").click
    expect(page).to have_css(".rs-row .f", count: 2)
    page.go_back
    at "Instance"
    expect(page).to have_field("Name", with: "web-1")
    expect(page).to have_checked_field("M")
    page.go_forward
    at "Volumes"
    expect(page).to have_css(".rs-row .f", count: 2)
    go_on
    at "Services"
    click_on "Skip"
    at "Review"
    page.go_back
    at "Services"
    page.go_back
    at "Volumes"
    page.refresh
    at "Volumes"
    click_on "Review"
    at "Review"
  end

  it "presses Continue on Enter, and never Back or Remove" do
    visit new_vm_request_path
    select "shop", from: "Tenant"
    choose "S"
    fill_in "Name", with: "web-1"
    find_field("Name").send_keys(:enter)
    at "Volumes"
    click_on "Add volume"
    find_by_id("volume_1_name").send_keys("data", :enter)
    expect(page).to have_css(".rs-err", text: "Type a size")
    fill_in "volume_1_size_gb", with: "1"
    find_by_id("volume_1_size_gb").send_keys(:enter)
    at "Services"
  end

  it "says the request is gone, or asks to sign in, when a button that changes the page in place finds neither" do
    fill_instance
    InstanceDraft.delete_all
    click_on "Add volume"
    at "Instance"
    select "shop", from: "Tenant"
    fill_in "Name", with: "web-1"
    choose "M"
    go_on
    at "Volumes"
    OperatorSession.find_each(&:revoke!)
    click_on "Add volume"
    expect(page).to have_button("Sign in with Google")
  end

  it "does the whole request with JavaScript off" do
    script_off!
    visit new_vm_request_path(tenant: "shop")
    click_on "Change" # the tenant's list, by a post
    select "shop", from: "Tenant"
    fill_in "Name", with: "web-1"
    choose "M"
    expect(page).to have_no_field("System disk")
    choose "Custom"
    fill_in "vCPU", with: "2"
    fill_in "Memory", with: "4"
    fill_in "System disk", with: "40"
    go_on
    at "Volumes"
    click_on "Add volume"
    fill_in "volume_1_name", with: "shop-data"
    fill_in "volume_1_size_gb", with: "100"
    go_on
    at "Services"
    check "Plausible"
    fill_in "Public hostname", with: "stats.example.net"
    choose "vm_request_services_plausible_data_volume_row_1"
    go_on
    at "Services"
    expect(page).to have_css("#card_docker .rs-err", text: "Choose where Docker keeps its files") # Docker is added after Continue
    choose "vm_request_services_docker_data_root_volume_row_1"
    go_on
    at "Review"
    page.go_back
    at "Services"
    expect(page).to have_checked_field("vm_request_services_plausible")
    click_on "Review"
    at "Review"
    click_on "Request instance"
    expect(page).to have_text("It needs your approval once it is ready.")
    expect(ChangeRequest.sole.services_file["services"]).to eq("docker" => { "data_root_volume" => "shop-data" }, "plausible" => { "hostname" => "stats.example.net", "data_volume" => "shop-data" })
  end
end

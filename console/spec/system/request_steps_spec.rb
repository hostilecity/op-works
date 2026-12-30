require "rails_helper"

# Request instance in the browser (REQUEST-STEPS; mockups request-steps-*.html): the whole request with the script and with
# JavaScript off, the browser's Back, Enter, and what the script adds.
RSpec.describe "Request instance's steps", type: :system do
  let(:image) { { label: "debian13-2026-w50", ovf_path: "/rails/storage/images/debian13-2026-w50.ova" } }
  let(:operator) { Operator.find_by!(email: "operator@example.com") }

  before do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return(image)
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
    choose "Debian 13"
    at "Instance"
    fill_in "Hostname", with: "web-1"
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
    find("#card_plausible summary").click
    fill_in "Public hostname", with: "stats.example.net"
    go_on
    expect(page).to have_css("#card_docker .field-error > span", text: "Choose where Docker keeps its files")
    expect(page.evaluate_script("document.activeElement.id")).to eq("vm_request_services_docker_data_root_volume_system") # the first problem
    choose "vm_request_services_plausible_data_volume_row_1"
    choose "vm_request_services_docker_data_root_volume_system"
    go_on

    at "Review"
    expect(page).to have_css("#review_plausible", text: "Data on volume shop-data")
    click_on "Not needed" # the deploy key (deploy_key_spec.rb)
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
    expect(page).to have_field("Hostname", with: "web-1")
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
    choose "Debian 13"
    select "shop", from: "Tenant"
    choose "S1 vCPU"
    fill_in "Hostname", with: "web-1"
    find_field("Hostname").send_keys(:enter)
    at "Volumes"
    click_on "Add volume"
    find_by_id("volume_1_name").send_keys("data", :enter)
    expect(page).to have_css(".field-error > span", text: "Type a size")
    fill_in "volume_1_size_gb", with: "1"
    find_by_id("volume_1_size_gb").send_keys(:enter)
    at "Services"
  end

  it "says the request is gone, or asks to sign in, when a button that changes the page in place finds neither" do
    fill_instance
    InstanceDraft.delete_all
    click_on "Add volume"
    at "Instance"
    choose "Debian 13"
    select "shop", from: "Tenant"
    fill_in "Hostname", with: "web-1"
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
    expect(page).to have_field("Hostname", disabled: true)
    choose "Debian 13"
    go_on # which opens the rest, and finds nothing wrong with it yet
    at "Instance"
    expect(page).to have_checked_field("Debian 13")
    expect(page).to have_no_css(".field-error")
    click_on "Change" # the tenant's list, by a post
    select "shop", from: "Tenant"
    fill_in "Hostname", with: "web-1"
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
    find("#card_plausible summary").click
    fill_in "Public hostname", with: "stats.example.net"
    choose "vm_request_services_plausible_data_volume_row_1"
    go_on
    at "Services"
    expect(page).to have_css("#card_docker .field-error > span", text: "Choose where Docker keeps its files") # Docker is added after Continue
    choose "vm_request_services_docker_data_root_volume_row_1"
    go_on
    at "Review"
    page.go_back
    at "Services"
    expect(page).to have_checked_field("vm_request_services_plausible")
    click_on "Review"
    at "Review"
    click_on "Not needed"
    click_on "Request instance"
    expect(page).to have_text("It needs your approval once it is ready.")
    expect(ChangeRequest.sole.services_file["services"]).to eq("docker" => { "data_root_volume" => "shop-data" }, "plausible" => { "hostname" => "stats.example.net", "data_volume" => "shop-data" })
  end

  # UBI-REQUEST (FR-8.5): nothing is chosen for the person, and what the system doesn't have can't be ticked.
  it "opens the rest once an operating system is chosen, and takes away what it doesn't have" do
    family!("ubuntu2604", enabled: true, fleet_agent_since: nil)
    family_image!("ubuntu2604")
    visit new_vm_request_path(tenant: "shop")
    at "Instance"
    expect(page).to have_no_checked_field("Debian 13").and have_no_checked_field("Ubuntu 26.04 LTS")
    expect(page).to have_field("Hostname", disabled: true)
    expect(accessibility_problems).to eq([])
    go_on
    expect(page).to have_css("#vm_request_family_error", text: "Choose an operating system")
    expect(page).to have_css(".field-error", count: 1)
    choose "Debian 13"
    expect(page).to have_no_css(".field-error, .rs-steps .bad")
    fill_in "Hostname", with: "web-1"
    choose "S1 vCPU"
    2.times { go_on && has_no_css?("#vm_request_family") }
    at "Services"
    check "Docker"
    check "Fleet agent"
    within(".rs-steps") { click_on "Instance" }
    choose "Ubuntu 26.04 LTS"
    go_on
    at "Volumes"
    go_on
    at "Services"
    expect(page).to have_css("#services_dropped", text: "Fleet agent was removed: it isn’t available on Ubuntu 26.04 LTS yet.")
    expect(page).to have_field("Fleet agent", disabled: true, checked: false) # which the script leaves alone
    expect(page).to have_checked_field("Docker")
    expect(accessibility_problems).to eq([])
    within(".rs-steps") { click_on "Instance" }
    choose "Debian 13"
    go_on
    at "Volumes"
  end

  it "shows the rails of the tenant chosen, with Protected chosen in each (RAILS-CREATE)" do
    railed_tenant!("pay", "protected", "private")
    railed_tenant!("media", "public", "protected")
    visit new_vm_request_path
    choose "Debian 13"
    expect(page).to have_no_css("legend", text: "Rail")
    select "pay", from: "Tenant"
    expect(page).to have_checked_field("vm_request_rail_pay_protected")
    choose "vm_request_rail_pay_private"
    select "media", from: "Tenant"
    expect(page).to have_no_field("vm_request_rail_pay_private")
    expect(page).to have_checked_field("vm_request_rail_media_protected")
    select "pay", from: "Tenant"
    expect(page).to have_checked_field("vm_request_rail_pay_protected")
    select "shop", from: "Tenant"
    expect(page).to have_no_css("legend", text: "Rail")
  end

  it "shows what Create tenant would make as it is chosen, and asks for at least one (RAILS-CREATE)" do
    state_bucket!(actor: operator)
    visit new_tenant_path
    expect(page).to have_css("#tenant_request_postures input:checked", count: 1).and have_button("Create tenant")
    check "tenant_request_postures_private"
    expect(page).to have_css(".what", text: "Protected reaches Private, on ports you expose")
    uncheck "tenant_request_postures_private"
    uncheck "tenant_request_postures_protected"
    expect(page).to have_text("Choose at least one").and have_no_button("Create tenant")
    expect(page).to have_css(".what", text: "Choose what will run here.")
  end

  it "shows what the rail chosen would be in Add a rail, and leaves with Escape (RAILS-ADD-DROP)" do
    state_bucket!(actor: operator)
    visit tenant_path("shop", tab: "settings")
    click_on "Add a rail"
    within("#add_rail_dialog") do
      expect(page).to have_checked_field("add_rail_protected").and have_text("10.27.192.0/28").and have_no_text("10.29.192.0/28")
      choose "add_rail_private"
      expect(page).to have_text("10.29.192.0/28").and have_no_text("10.27.192.0/28")
    end
    page.driver.browser.keyboard.type(:escape)
    expect(page).to have_no_css("#add_rail_dialog")
    click_on "Add a rail"
    choose "add_rail_private"
    click_on "Add rail"
    expect(page).to have_css("h1", text: "Add a private rail to shop")
  end
end

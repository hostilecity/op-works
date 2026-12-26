require "rails_helper"

# How every form says what is wrong (QA-FORMS): the console's own line under the field, the first wrong field focused, an
# empty field asked for in a few words, and a line gone once its field is changed.
RSpec.describe "A form's errors", type: :system do
  before do
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 1000, set_by_label: "owner@example.com")
    Integration.for("state_bucket").update!(settings: { "bucket" => "homelab-state", "prefixes" => %w[projects/ tenants/] }, credential_box: "box", credential_set_at: Time.current)
    sign_in_in_browser
  end

  def focused = page.evaluate_script("document.activeElement.id")

  def errors = page.all(".field-error").map { [ _1["id"], _1.text ] }

  # Marked and described while it is wrong, and neither once it is changed.
  def expect_marked(id, wrong)
    expect(page).to have_css("##{id}#{"[aria-invalid=true][aria-describedby~=#{id}_error]" if wrong}#{":not([aria-invalid])" unless wrong}")
  end

  it "Create tenant: asks for a name, says its rule in red in the hint's place, and shows no wrong name in what it creates" do
    visit new_tenant_path
    click_on "Open change"
    expect(errors).to eq([ [ "tenant_request_name_error", "Enter a name" ] ])
    expect(focused).to eq("tenant_request_name")
    expect_marked("tenant_request_name", true)
    expect(page.evaluate_script("(({ borderColor, outlineStyle, outlineOffset }) => [borderColor, outlineStyle, outlineOffset])(getComputedStyle(document.activeElement))")).to eq([ "rgb(217, 48, 37)", "solid", "2px" ]) # red inside the ring

    fill_in "Tenant name", with: "Shop!"
    expect(errors).to be_empty
    expect_marked("tenant_request_name", false)
    expect(page).to have_css("#tenant_request_name_hint", text: "t_<name>")
    expect(find("section.what")).to have_text("t_<name>").and have_no_text("Shop!")
    click_on "Open change" # the browser's own check: the pattern is one that Chromium reads
    expect(errors).to eq([ [ "tenant_request_name_error", TenantRequest::NAME_RULE ] ])
    expect(page).to have_no_css("#tenant_request_name_hint")
    expect(page.evaluate_script("getComputedStyle(document.querySelector('.field-error')).color")).to eq("rgb(165, 14, 14)")

    fill_in "Tenant name", with: "network" # which only the server refuses
    click_on "Open change"
    expect(page).to have_css("#tenant_request_name_error", text: "network is reserved")
    expect(focused).to eq("tenant_request_name")
    expect(find("section.what")).to have_text("t_<name>").and have_no_text("t_network")
    fill_in "Tenant name", with: "shop"
    expect(errors).to be_empty
    expect(find("section.what")).to have_text("t_shop")
  end

  it "Sizes: says each empty or wrong field in the console's words, one line each, in the form and in the row edited" do
    type = InstanceType.create!(name: "S", vcpus: 1, memory_gb: 2, disk_gb: 40)
    visit sizes_path(edit: type.id)
    fill_in "instance_type[vcpus]", id: "new_instance_type_vcpus", with: "0"
    2.times { click_on "Add size" }
    expect(errors).to eq([ [ "new_instance_type_name_error", "Enter a name" ], [ "new_instance_type_vcpus_error", "Use 1 or more" ],
                           [ "new_instance_type_memory_gb_error", "Enter a number" ], [ "new_instance_type_disk_gb_error", "Enter a number" ] ])
    expect(focused).to eq("new_instance_type_name")
    fill_in "instance_type[vcpus]", id: "new_instance_type_vcpus", with: "2"
    expect(page).to have_css(".field-error", count: 3)
    expect_to_fit

    fill_in "instance_type[vcpus]", id: "edit_instance_type_vcpus", with: ""
    click_on "Save", exact: true
    expect(page).to have_css("#edit_instance_type_vcpus_error", text: "Enter a number")
    expect(focused).to eq("edit_instance_type_vcpus")
  end

  it "Service secrets: the browser's and the server's in one place" do
    visit service_secrets_path
    click_on "Save"
    expect(errors).to eq([ [ "service_secret_name_error", "Enter a name" ], [ "service_secret_value_error", "Enter a value" ] ])
    fill_in "Name", with: "DB_PASSWORD"
    expect(errors.map(&:first)).to eq([ "service_secret_value_error" ])
    expect(page).to have_css("#service_secret_name_hint").and have_no_css("#service_secret_value_hint")
  end

  it "a group of choices and a box to tick are said once, outside their labels" do
    visit new_tenant_path
    page.execute_script(<<~JS)
      document.querySelector("form.new-tenant").insertAdjacentHTML("afterbegin", `<fieldset id="ways"><label><input type="radio" name="way" required id="way_a">A</label><label><input type="radio" name="way" required id="way_b">B</label></fieldset>
        <label id="sure_label"><input type="checkbox" required id="sure">Sure</label><label for="when">When</label><select required id="when"><option value=""></option></select>
        <label for="mail">Mail</label><input type="email" id="mail" value="x"><label for="step">Step</label><input type="number" min="1" id="step" value="1.5"><label for="most">Most</label><input type="number" max="3" id="most" value="4">
        <label for="odd">Odd</label><input pattern="a" value="b" id="odd"><label for="free">Free</label><input required id="free"><label for="own">Own</label><input id="own">`)
      document.getElementById("own").setCustomValidity("Not this one")
    JS
    click_on "Open change"
    expect(errors.to_h).to eq([ [ "way_a_error", "Choose one" ], [ "sure_error", "Tick this to go on" ], [ "when_error", "Choose one" ], [ "mail_error", "Enter an email address, such as name@example.com" ],
                           [ "step_error", "Use a whole number" ], [ "most_error", "Use 3 or less" ], [ "odd_error", "This doesn't fit" ], [ "free_error", "Fill this in" ], [ "own_error", "Not this one" ],
                           [ "tenant_request_name_error", "Enter a name" ] ].to_h)
    expect(page).to have_css("#ways > .field-error").and have_css("#sure_label + .field-error")
    choose "B"
    check "Sure"
    expect(page).to have_no_css("#way_a_error, #sure_error")
  end

  describe "Request instance" do
    before do
      allow(Rails.configuration.x.console).to receive(:[]).and_call_original
      allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ label: "debian13-2026-w50", ovf_path: "/rails/storage/images/debian13-2026-w50.ova" })
      new_tenant!("shop", posture: "public", root_written: true)
      cloudflare_checked!("example.net", "example.com")
      Integration.for("vm_access").update!(settings: { user: "engineer" }, credential_box: "box", credential_set_at: Time.current)
      visit new_vm_request_path(tenant: "shop")
      choose "Custom"
      { "vCPU" => 2, "Memory" => 4, "System disk" => 40 }.each { |field, value| fill_in field, with: value }
    end

    it "asks for a hostname in a few words, says the rule only for a wrong one, and stops once it is changed" do
      find_by_id("continue").click
      expect(page).to have_css("#vm_request_name_error", text: /\AEnter a name\z/)
      expect(page).to have_css("#vm_request_dns_zone_error", text: "Choose a domain")
      expect(focused).to eq("vm_request_name")
      find_by_id("vm_request_domain").click
      find(".hn-option", text: "example.net").click
      expect(page).to have_no_css("#vm_request_dns_zone_error")
      fill_in "Hostname", with: "Web 1"
      expect(errors).to be_empty
      find_by_id("continue").click
      expect(page).to have_css("#vm_request_name_error", text: "Hostname must be 2 to 63")
      expect(page).to have_css(".rs-steps li.now.bad", text: "has a problem")
      fill_in "Hostname", with: "web-1"
      expect(errors).to be_empty
      expect(page).to have_css(".rs-steps li.now:not(.bad)", exact_text: "Instance")
    end

    it "asks past 80% of the host with no red mark on the step or on Review" do
      find_by_id("vm_request_domain").click
      find(".hn-option", text: "example.net").click
      fill_in "Hostname", with: "web-1"
      fill_in "Memory", with: "27"
      find_by_id("continue").click
      expect(page).to have_css("#vm_request_warning", text: "Go ahead anyway")
      expect(page).to have_css(".rs-steps li.now:not(.bad)")
      check "Go ahead anyway"
      expect(page).to have_css("#vm_request_warning")
      fill_in "Memory", with: "4" # another size: the question is gone
      expect(page).to have_no_css("#vm_request_warning")
      fill_in "Memory", with: "27"
      find_by_id("continue").click
      expect(page).to have_css("#vm_request_warning")
      fill_in "Memory", with: "4"
      [ "Volumes", "Services", "Review" ].each do |step|
        find_by_id("continue").click
        expect(page).to have_css(".rs-steps [aria-current=step]", text: step)
      end
      review = current_path
      find("#review_instance button").click
      fill_in "Memory", with: "27"
      find_by_id("continue").click
      expect(page).to have_css("#vm_request_warning")
      visit review
      expect(page).to have_css(".rs-steps li.open", text: "Instance")
      expect(page).to have_css("#review_instance:not(.bad) .field-error.ask")
      expect(page).to have_no_css(".rs-steps .bad")
    end
  end

  it "gives every select the console's arrow" do
    visit audit_log_path
    looks = page.evaluate_script("[...document.querySelectorAll('select')].map((s) => { const c = getComputedStyle(s); return [c.appearance, c.backgroundImage.includes('svg'), c.paddingRight] })")
    expect(looks.uniq).to eq([ [ "none", true, "32px" ] ])
  end
end

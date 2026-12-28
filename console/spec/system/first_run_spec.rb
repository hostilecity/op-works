require "rails_helper"

# A new console's screens (FIRST-RUN), as spec/system/accessibility_spec.rb checks those of one in use.
RSpec.describe "A new console", :new_console, type: :system do
  def connection!(provider, state, **)
    Integration.find_or_initialize_by(provider:).update!(settings: Integrations::Catalog.fetch(provider).fields.to_h { [ _1.name, "example" ] }, credential_box: "x", credential_set_at: 1.hour.ago,
                                                         last_checked_at: Time.current, last_check_state: state, **)
  end

  it "has nothing for axe to find, at 1400 and 390 px, and follows a step from its button" do
    Heartbeat.beat!("worker")
    connection!("vsphere", "passed")
    connection!("github_app", "failed", check_results: [ { "ok" => false, "text" => "No." } ])
    connection!("cloudflare", nil)
    Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, state: "running", heartbeat_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
    sign_in_in_browser
    found = [ root_path, instances_path, images_path, tenants_path, new_tenant_path, new_vm_request_path ].flat_map do |path|
      visit path
      [ 1400, 390 ].flat_map do |width|
        page.driver.browser.resize(width:, height: 900)
        expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= width
        accessibility_problems.map { "#{path} at #{width}: #{_1}" }
      end
    end
    expect(found).to eq([])

    visit root_path
    find("#setup_authenticator a.btn").click
    expect(page).to have_current_path(setup_second_factor_path) # before anything asks for its code (UX-CONSISTENCY)
    enrol_second_factor(Operator.first)
    visit root_path
    click_on "Open"
    expect(page).to have_current_path(edit_integration_path("github_app"))
    visit root_path
    find("#setup_tenant .hit").click # the whole row opens
    expect(page).to have_current_path(new_tenant_path)
  end
end

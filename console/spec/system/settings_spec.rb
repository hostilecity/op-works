require "rails_helper"

# Settings in the browser (NEW-LOOK; mockup settings-v3.html): its three lists and their forms at every width.
RSpec.describe "Settings", type: :system do
  before { sign_in_in_browser }

  it "fits at every width: integrations, one that fails with a long name among them, and one's page" do
    saved = { settings: { "url" => "https://a-firewall-with-a-long-name.management.example.net", "certificate_sha256" => nil }, credential_box: "box", credential_set_at: 7.months.ago }
    Integration.for("opnsense").update!(**saved, last_checked_at: Time.current, last_check_state: "failed", check_results: [ { "ok" => false, "text" => "Couldn't connect to a-firewall-with-a-long-name.management.example.net on 443" } ], last_success_at: 2.years.ago)
    Integration.for("cloudflare").update!(settings: { "zones" => %w[example.com example.net another-example.org] }, credential_box: "box", credential_set_at: 2.days.ago, last_success_at: Time.current)
    visit integrations_path
    expect(page).to have_css(".tn .stt.bad", text: "Not working")
    expect_to_fit
    visit edit_integration_path("opnsense")
    expect(page).to have_css("h1", text: "OPNsense")
    expect_to_fit
  end

  it "fits at every width: sizes, one being edited, and what the host has" do
    HostCapacity.create!(vcpus: 96, memory_gb: 1024, disk_gb: 32_768, set_by_label: "someone-with-a-long-name@example.com")
    types = [ "Small", "A size with a name of forty letters, 40" ].each_with_index.map { |name, i| InstanceType.create!(name: name.first(40), vcpus: 2 + i, memory_gb: 512, disk_gb: 12_000) }
    visit sizes_path
    expect(page).to have_css(".tn", count: 2)
    expect_to_fit
    visit sizes_path(edit: types.last.id)
    expect(page).to have_css("input[aria-label=\"vCPU of #{types.last.name}\"]")
    expect_to_fit
  end

  it "fits at every width: service secrets, set, not set and used by several" do
    ServiceSecret.create!(name: "PAYMENTS_AND_INVOICES_REPORTING_DATABASE_PASSWORD_FOR_NIGHTLY", box: "box", set_at: Time.current, set_by_label: "someone-with-a-long-name@example.com")
    %w[payments-and-invoices-1 payments-and-invoices-2].each do |name|
      InstanceService.create!(tenant: "legacy/fleet", name:, state: "generated", services: { "postgres" => { "app_password" => { "secret" => "APP_DB_PASSWORD" } } }, commit_sha: "a" * 40, synced_at: Time.current)
    end
    visit service_secrets_path
    expect(page).to have_css(".tn", count: 2).and have_css(".stt.bad", text: "Not set")
    expect_to_fit
  end

  it "fits at every width when an integration's fields are refused, each saying why in full" do
    secret = enrol_second_factor(Operator.last).first
    visit edit_integration_path("fleet_cmdb")
    fill_in "API address", with: "http://somewhere"
    click_on "Save and test"
    find("#second_factor_dialog input", match: :first).set(totp_code(secret))
    expect(page).to have_css("#integration_settings_url_error", text: "API address must")
    expect_to_fit
  end
end

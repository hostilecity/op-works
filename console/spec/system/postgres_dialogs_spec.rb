require "rails_helper"

# The PostgreSQL tab's dialogs in the browser (SERVICE-TABS-POSTGRES): what each choice shows, and that they fit a phone.
RSpec.describe "PostgreSQL's dialogs", type: :system do
  let!(:web) { Instance.create!(tenant: "legacy/shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true, power_state: "on", observed_at: Time.current) }

  before do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant: web.tenant, name: web.name, state: "generated", commit_sha: "a" * 40, synced_at: Time.current,
                            services: { "docker" => {}, "postgres" => { "app_user" => "shop", "app_databases" => %w[shop_production], "app_password" => { "secret" => "SHOP_DB_PASSWORD" } },
                                        "backup_agent" => { "method" => "pg_dump", "databases" => %w[shop_production], "interval" => "daily", "at" => "02:00" } })
    Integration.where(provider: "backup_bucket").delete_all
    allow(Integration).to receive(:for).and_call_original
    allow(Integration).to receive(:for).with("backup_bucket").and_return(instance_double(Integration, set_up?: true, settings: { "bucket" => "backups" }))
    sign_in_in_browser
  end

  it "says what a restore overwrites only when Replace is chosen" do
    visit instance_path(web, tab: "postgres", dialog: "restore")
    expect(page).to have_checked_field("restore_mode_new")
    expect(page).to have_no_text("What it overwrites")
    expect(find("dialog .svc-df button").text).to eq("Restore")
    choose "restore_mode_replace"
    expect(page).to have_text("What it overwrites")
    expect(find("dialog .svc-df button").text).to eq("Next")
    choose "restore_mode_new"
    expect(page).to have_no_text("What it overwrites")
  end

  # The services file's path, of an instance whose name has no hyphen to break it at.
  it "fit a phone" do
    page.driver.browser.resize(width: 390, height: 844)
    %w[backup_settings restore].each do |dialog|
      visit instance_path(web, tab: "postgres", dialog:)
      expect(page).to have_css("dialog[open]")
      expect(page.evaluate_script("[document.documentElement.scrollWidth, document.querySelector('dialog[open]').scrollWidth - document.querySelector('dialog[open]').clientWidth]")).to eq([ 390, 0 ])
    end
  end
end

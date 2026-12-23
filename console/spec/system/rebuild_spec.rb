require "rails_helper"

# The Settings tab's Rebuild dialog in the browser (VOLUME-REBUILD; mockups settings-tab*.html): opened from the Image
# card, closed again, its button on once the name is typed, and Skip the backup asking for a code.
RSpec.describe "Rebuild", type: :system do
  let(:image) { "/rails/storage/images/debian13-2026-w47/debian13-2026-w47.ova" }
  let(:values) do
    { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => image }
  end
  let!(:instance) do
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on",
                     guest_id: "debian11_64Guest", ovf_path: image, disk_count: 1, file_values: values, observed_at: Time.current)
  end

  before do
    vm_access!
    build = Run.create!(job_type: "image_build", state: "succeeded", parameters: { "family" => "debian13" }, started_by_type: "system", started_by_label: "system")
    Image.create!(family: "debian13", version: "debian13-2026-w51", state: "built", build_run: build, built_at: 1.week.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                  ova_path: "/rails/storage/images/debian13-2026-w51/debian13-2026-w51.ova", promoted_at: 1.day.ago)
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", commit_sha: "a" * 40, synced_at: Time.current,
                            services: { "postgres" => {}, "backup_agent" => { "method" => "pg_dump", "databases" => [ "app" ], "interval" => "weekly", "at" => "03:00" } })
    sign_in_in_browser
  end

  it "opens and closes from the card, keeps Rebuild off until the name is typed, and asks for a code to skip the backup" do
    visit instance_path(instance, tab: "settings")
    within("#rebuild") { click_on "Rebuild" }
    within("#rebuild_dialog") do
      expect(page).to have_text("PostgreSQL's data is on the system disk and will be lost.")
      expect(page).to have_button("Rebuild", disabled: true)
      fill_in "Type db-1 to confirm", with: "db-1"
      expect(page).to have_button("Rebuild", disabled: false)
      click_on "Cancel"
    end
    expect(page).to have_no_css("#rebuild_dialog")
    expect(page).to have_current_path(instance_path(instance, tab: "settings"), ignore_query: false)

    within("#rebuild") { click_on "Rebuild" }
    click_on "Skip the backup"
    within("#rebuild_dialog") do
      expect(page).to have_text("No backup is taken first.")
      fill_in "Type db-1 to confirm", with: "db-1"
      click_on "Rebuild"
    end
    within("#second_factor_dialog") do # over it
      expect(page).to have_text("You need an authenticator app to rebuild db-1 without a backup.")
      click_on "Cancel"
    end
    within("#rebuild_dialog") { click_on "Back up first instead" }
    expect(page).to have_css("#rebuild_skip")
  end
end

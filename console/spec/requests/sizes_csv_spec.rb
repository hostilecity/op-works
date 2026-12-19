require "rails_helper"

# An instance's size samples as CSV (P5-SIZES, FR-5.5), from the PostgreSQL tab. The Sizes card went from the Services
# tab: disks are on Disks (VOLUME-DISKS, spec/requests/disks_spec.rb).
RSpec.describe "Instance sizes", :signed_in, type: :request do
  let!(:instance) { Instance.create!(tenant: "legacy/fleet", name: "app-1", address: "module.app-1", in_git: true, in_state: true) }

  before { freeze_time } # a check's samples share one time

  def sample(kind, subject, bytes, days_ago, capacity: nil)
    SizeSample.create!(tenant: "legacy/fleet", name: "app-1", kind:, subject:, bytes:, capacity:, taken_at: days_ago.days.ago)
  end

  it "downloads the window's samples as CSV, quoting what needs it" do
    sample("filesystem", "/mnt/a,b", 5, 1, capacity: 10)
    sample("database", "=HYPERLINK(1)", 3, 1)
    sample("database", "app_production", 7, 1)
    sample("database", "app_production", 6, 100) # outside the window
    get sizes_instance_path(instance, format: :csv)
    expect(response.media_type).to eq("text/csv")
    rows = response.body.lines(chomp: true)
    expect(rows.first).to eq("taken_at,kind,subject,bytes,capacity")
    expect(rows.drop(1).map { _1.split(",", 2).last }).to contain_exactly("database,app_production,7,", "filesystem,\"/mnt/a,b\",5,10", "database,'=HYPERLINK(1),3,")
  end
end

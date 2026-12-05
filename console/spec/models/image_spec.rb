require "rails_helper"
require "fugit"

# Images (P3-BUILD, FR-3.1).
RSpec.describe Image do
  let(:run) { Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, **Run.starter_columns(Audit::SYSTEM)) }

  it "names each week's build after the week it starts, Sunday first, with -2, -3… for more in one week (R93-11)" do
    sunday = Time.utc(2026, 11, 22, 3) # the scheduled build: ISO week 48 starts the next day
    expect(described_class.next_version(sunday)).to eq("debian13-2026-w48")
    described_class.create!(version: "debian13-2026-w48", build_run: run)
    wednesday = Time.utc(2026, 11, 25, 14) # a Build now in the same week
    expect(described_class.next_version(wednesday)).to eq("debian13-2026-w48-2")
    expect(described_class.next_version(Time.utc(2026, 11, 29, 3))).to eq("debian13-2026-w49") # the next Sunday: clean
    described_class.create!(version: "debian13-2026-w48-2", build_run: run)
    described_class.create!(version: "debian13-2026-w48-4", build_run: run)
    expect(described_class.next_version(wednesday)).to eq("debian13-2026-w48-3")
    expect(described_class.next_version(Time.utc(2027, 1, 1))).to eq("debian13-2026-w53") # ISO weeks cross the year
  end

  it "keeps a built image's facts, and knows only its states" do
    expect { described_class.create!(version: "debian13-x", build_run: run, state: "built") }.to raise_error(ActiveRecord::StatementInvalid, /images_built_has_facts/)
    expect(described_class.new(version: "debian13-x", build_run: run, state: "promoted")).not_to be_valid
    expect(described_class.new(version: "Bad Name", build_run: run)).not_to be_valid
  end

  it "starts a build unless one is queued or running" do
    first = described_class.build!(actor: Audit::SYSTEM)
    expect(first).to have_attributes(job_type: "image_build", state: "queued", started_by_label: "system")
    expect(described_class.build!(actor: Audit::SYSTEM)).to be_nil
    first.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current)
    expect(described_class.build!(actor: Audit::SYSTEM)).to be_a(Run)
  end

  it "is built every Sunday by the schedule" do
    expect { ScheduledImageBuildJob.perform_now }.to change { Run.where(job_type: "image_build", started_by_type: "system").count }.by(1)
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml")).dig("production", "build_image")
    expect(schedule).to eq("class" => "ScheduledImageBuildJob", "schedule" => "0 3 * * 0 Etc/UTC")
    expect(Fugit.parse(schedule["schedule"]).next_time(Time.utc(2026, 11, 18)).to_t.utc).to eq(Time.utc(2026, 11, 22, 3))
  end
end

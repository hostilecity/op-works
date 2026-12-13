require "rails_helper"

# Activity and Overview refresh when a run appears or changes state (P1-OVERVIEW), merged into one refresh per burst
# (review R83-3). Each step is counted, so a missing broadcast on any of them fails (review R83-2).
RSpec.describe Run do
  it "asks pages showing runs to refresh when one is created, claimed and finished" do
    allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
    run = described_class.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", **described_class.starter_columns(Audit::SYSTEM))
    expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).with(:runs).once
    run.claim!(worker: "w")
    expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).with(:runs).twice
    run.finish!("succeeded")
    expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).with(:runs).thrice
  end
end

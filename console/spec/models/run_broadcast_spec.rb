require "rails_helper"

# Activity and Overview refresh when a run appears or changes state (P1-OVERVIEW).
RSpec.describe Run do
  it "asks pages showing runs to refresh when one is created or claimed" do
    allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
    run = described_class.create!(job_type: "plan", parameters: { "project" => "fleet" }, project: "fleet", **described_class.starter_columns(Audit::SYSTEM))
    run.run_callbacks(:commit)
    expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with(:runs).at_least(:once)
    run.claim!(worker: "w")
    expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with(:runs).at_least(:twice)
  end
end

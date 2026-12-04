require "rails_helper"

# Drift is found within the hour (P1-DRIFT, AC-1.2): every project gets a read-only plan, started by the system.
RSpec.describe RefreshPlansJob do
  it "starts a plan for each project not already planning, as the system, and is scheduled hourly in production" do
    Run.create!(job_type: "plan", parameters: { "project" => "fleet" }, project: "fleet", state: "queued", **Run.starter_columns(Audit::SYSTEM))
    expect { described_class.perform_now }.to change(Run, :count).by(Rails.configuration.x.console.fetch(:projects).size - 1)
    started = Run.where.not(project: "fleet")
    expect(started.pluck(:job_type, :started_by_type).uniq).to eq([ [ "plan", "system" ] ])
    expect(started.map { _1.parameters["project"] }).to match_array(Rails.configuration.x.console.fetch(:projects) - [ "fleet" ])
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production").fetch("refresh_plans")
    expect(schedule).to eq("class" => "RefreshPlansJob", "schedule" => "every hour at minute 7")
  end
end

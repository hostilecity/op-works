require "rails_helper"

# The service tabs' scheduled reads (owner, 2026-12-17): the worker reads each GitHub runner every 5 minutes and each
# PostgreSQL server hourly. Those the system started stay out of Activity, Overview and a tenant's runs unless they
# failed; a read someone started is listed as any run; each VM's tab still links its latest; successful ones are pruned
# after a week with their log lines. A tenant root of the spec's own.
RSpec.describe "Scheduled reads", :signed_in, type: :request do
  let!(:tenant) { new_tenant!("runner", posture: "public", state: "ready", interface_identifier: "opt9", root_written: true) }

  def page = Nokogiri::HTML(response.body)

  def read!(job_type, state, actor: Audit::SYSTEM, finished_at: Time.current, **attributes)
    Run.create!(job_type:, parameters: { "tenant" => "runner", "instance" => "runner" }, root: "runner", state:, finished_at:, **Run.starter_columns(actor), **attributes)
  end

  def linked(path)
    get path
    page.css("a[href^='/runs/']").map { _1["href"] }.uniq
  end

  it "lists a scheduled read only when it failed, and any read someone started, on Activity, Overview and the tenant" do
    hidden = [ read!("runner_read", "succeeded"), read!("postgres_read", "succeeded"), read!("runner_read", "running", finished_at: nil),
               read!("postgres_read", "queued", finished_at: nil), read!("runner_read", "cancelled") ]
    shown = [ read!("runner_read", "failed", failure_reason: "check_failed"), read!("postgres_read", "failed", failure_reason: "error"),
              read!("runner_read", "succeeded", actor: operator), read!("size_check", "succeeded") ]
    expected = shown.reverse.map { run_path(_1) }
    expect(linked(activity_path)).to eq(expected)
    expect(linked(activity_path(type: "runner_read"))).to eq([ shown[2], shown[0] ].map { run_path(_1) })
    expect(linked(root_path)).to eq(expected)
    expect(linked(tenant_path("runner", tab: "activity"))).to eq(expected)
    hidden.each do |run|
      get run_path(run)
      expect(response).to have_http_status(:ok) # still its own page, linked from its VM's tab
    end
  end

  it "prunes the system's successful scheduled reads after a week, with their log lines, and nothing else" do
    old = read!("runner_read", "succeeded", finished_at: 8.days.ago)
    RunLogLine.create!(run: old, position: 0, stream: "out", text: "ok")
    RunnerRead.create!(tenant: "runner", name: "runner", run: old, state: "online", read_at: 8.days.ago)
    kept = [ read!("runner_read", "succeeded", finished_at: 6.days.ago), read!("runner_read", "failed", finished_at: 8.days.ago, failure_reason: "error"),
             read!("runner_read", "succeeded", actor: operator, finished_at: 8.days.ago), read!("postgres_read", "succeeded", finished_at: 8.days.ago),
             read!("size_check", "succeeded", finished_at: 8.days.ago) ]
    expect(Run.prune_scheduled_reads!("runner_read")).to eq(1)
    expect(Run.exists?(old.id)).to be(false)
    expect(RunLogLine.where(run_id: old.id)).to be_empty
    expect(RunnerRead.sole.run_id).to be_nil
    expect(Run.pluck(:id)).to match_array(kept.map(&:id))
    expect(Run.prune_scheduled_reads!("runner_read")).to eq(0)
    expect(Run.prune_scheduled_reads!("postgres_read")).to eq(1)
    expect { Run.prune_scheduled_reads!("size_check") }.to raise_error(ArgumentError, "size_check isn't a scheduled read")

    stub_const("Run::PRUNE_BATCH", 2)
    3.times { read!("runner_read", "succeeded", finished_at: 9.days.ago) }
    expect(Run.prune_scheduled_reads!("runner_read")).to eq(2)
    expect { RunnerReadsJob.perform_now }.to change(Run, :count).by(-1) # each schedule prunes its own, even with nothing to read
    read!("postgres_read", "succeeded", finished_at: 9.days.ago)
    expect { PostgresReadsJob.perform_now }.to change(Run, :count).by(-1)
  end
end

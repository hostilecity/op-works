require "rails_helper"

# The service tabs' scheduled reads (owner, 2026-12-17): the worker reads each GitHub runner every 5 minutes and each
# PostgreSQL server hourly. Those the system started stay out of Activity and a tenant's runs while queued,
# running or once succeeded (FR-1.4); failed and cancelled ones are listed, a read someone started is listed as any
# run, and each keeps its run page. A tenant root of the spec's own.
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

  it "lists a scheduled read only when it failed or was cancelled, and any read someone started, on Activity and the tenant's page" do
    hidden = [ read!("runner_read", "succeeded"), read!("postgres_read", "succeeded"), read!("runner_read", "running", finished_at: nil),
               read!("postgres_read", "queued", finished_at: nil) ]
    shown = [ read!("runner_read", "failed", failure_reason: "check_failed"), read!("postgres_read", "failed", failure_reason: "error"), read!("runner_read", "cancelled"),
              read!("runner_read", "succeeded", actor: operator), read!("size_check", "succeeded") ]
    expected = shown.reverse.map { run_path(_1) }
    expect(linked(other_activity_path)).to eq(expected)
    expect(linked(other_activity_path(show: "every"))).to eq(expected)
    expect(linked(other_activity_path(type: "runner_read"))).to eq([ shown[3], shown[2], shown[0] ].map { run_path(_1) })
    expect(linked(tenant_path("runner", tab: "activity"))).to eq(expected)
    hidden.each do |run|
      get run_path(run)
      expect(response).to have_http_status(:ok) # still its own page, linked from its VM's tab
    end
  end
end

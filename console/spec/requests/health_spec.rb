require "rails_helper"

# /health (P1-DEPLOY, NFR-3).
RSpec.describe "Health", type: :request do
  def body = JSON.parse(response.body)

  it "is ok when the database answers and the worker beat recently, signed out" do
    Heartbeat.beat!("worker", now: 30.seconds.ago)
    get health_path
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(body).to include("status" => "ok", "database" => { "ok" => true }, "deploy" => { "paused" => false },
                            "newest_image" => { "tracked" => true, "age_days" => nil },
                            "overdue_backups" => { "tracked" => false, "count" => nil, "arrives_in" => "P5-RUNS" })
    expect(body["worker"]).to include("ok" => true, "age_seconds" => 30)
  end

  it "is degraded (503) when the worker hasn't beaten, or the database is down" do
    get health_path
    expect(response).to have_http_status(:service_unavailable)
    expect(body).to include("status" => "degraded", "worker" => { "ok" => false, "last_heartbeat_at" => nil, "age_seconds" => nil })
    Heartbeat.beat!("worker", now: 10.minutes.ago)
    get health_path
    expect(body.dig("worker", "ok")).to be(false)
    allow(ActiveRecord::Base.connection).to receive(:select_value).with("SELECT 1").and_raise(ActiveRecord::ConnectionNotEstablished)
    get health_path
    expect(body).to include("status" => "degraded", "database" => { "ok" => false })
  end

  it "shows a deploy's pause" do
    Heartbeat.beat!("worker")
    DeployPause.pause!(revision: nil)
    get health_path
    expect(body["deploy"]).to eq("paused" => true)
  end

  it "is beaten by the worker's recurring recovery" do
    freeze_time do
      RecoverInterruptedRunsJob.perform_now
      expect(Heartbeat.at("worker")).to eq(Time.current)
    end
  end

  it "reports the newest image's age (P3-BUILD)" do
    Heartbeat.beat!("worker")
    run = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, **Run.starter_columns(Audit::SYSTEM))
    Image.create!(family: "debian13", version: "debian13-2026-w47", build_run: run, state: "built", commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_path: "/x.ova", ova_sha256: "c" * 64,
                  built_at: 9.days.ago - 1.hour)
    get health_path
    expect(body["newest_image"]).to eq("tracked" => true, "age_days" => 9)
  end
end

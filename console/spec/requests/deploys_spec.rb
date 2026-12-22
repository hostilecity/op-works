require "rails_helper"

# The deploy hooks' routes (P1-DEPLOY, DEC-11): pause runs before Kamal boots the new worker, resume after.
RSpec.describe "Deploy pause", type: :request do
  let(:token) { "deploy-token-#{'x' * 40}" }
  let(:operator) { create(:operator) }
  let(:headers) { { "Authorization" => "Bearer #{token}" } }

  around do |example|
    saved = ENV["DEPLOY_TOKEN"]
    ENV["DEPLOY_TOKEN"] = token
    example.run
  ensure
    ENV["DEPLOY_TOKEN"] = saved
  end

  def body = JSON.parse(response.body)

  it "pauses, shows the pause, and resumes, recording each in the audit log" do
    Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, state: "running", **Run.starter_columns(operator))
    post deploy_pause_path, params: { revision: "abc1234" }, headers:, as: :json
    expect(response).to have_http_status(:ok)
    expect(body).to include("paused" => true, "revision" => "abc1234", "running" => { "plan" => 1 })
    get(deploy_status_path, headers:)
    expect(body["paused"]).to be(true)
    post(deploy_resume_path, headers:)
    expect(body).to include("paused" => false, "since" => nil)
    post(deploy_resume_path, headers:) # again, as a failed deploy's clean-up would
    expect(response).to have_http_status(:ok)
    expect(AuditEvent.order(:id).pluck(:action, :actor_label)).to eq([ %w[deploy.paused system], %w[deploy.resumed system] ])
  end

  it "answers 409 while a run is applying, naming it, and doesn't pause" do
    apply = Run.create!(job_type: "apply", parameters: {}, state: "running", **Run.starter_columns(operator))
    post(deploy_pause_path, params: { revision: "abc1234" }, headers:)
    expect(response).to have_http_status(:conflict)
    expect(body).to include("paused" => false, "error" => "a run that changes infrastructure is running", "busy_runs" => [ { "id" => apply.id, "job_type" => "apply" } ])
    expect(AuditEvent.sole).to have_attributes(action: "deploy.refused", changeset: { "revision" => "abc1234", "busy_runs" => [ apply.id ] })
  end

  it "records a wait's first and last refusal, not each time it asks again, and one pause for the workflow's and the hook's" do
    apply = Run.create!(job_type: "apply", parameters: {}, state: "running", **Run.starter_columns(operator))
    [ {}, { again: 1 }, { again: 1 }, {} ].each do |more|
      post(deploy_pause_path, params: { revision: "abc1234", **more }, headers:)
      expect(response).to have_http_status(:conflict)
    end
    apply.update_columns(state: "succeeded")
    post(deploy_pause_path, params: { revision: "abc1234", again: 1 }, headers:)
    post(deploy_pause_path, params: { revision: "abc1234" }, headers:)
    expect(response).to have_http_status(:ok)
    expect(AuditEvent.order(:id).pluck(:action)).to eq(%w[deploy.refused deploy.refused deploy.paused])
    post(deploy_pause_path, params: { revision: "def5678" }, headers:) # another deploy's
    expect(AuditEvent.where(action: "deploy.paused").count).to eq(2)
  end

  it "keeps only a revision that looks like a commit" do
    post(deploy_pause_path, params: { revision: "<script>" }, headers:)
    expect(body["revision"]).to be_nil
  end

  it "refuses a missing or wrong token, and has no routes without a long enough DEPLOY_TOKEN" do
    post deploy_pause_path
    expect(response).to have_http_status(:unauthorized)
    post deploy_pause_path, headers: { "Authorization" => "Bearer #{token}x" }
    expect(response).to have_http_status(:unauthorized)
    expect(DeployPause.count).to eq(0)
    ENV["DEPLOY_TOKEN"] = "short"
    post deploy_pause_path, headers: { "Authorization" => "Bearer short" }
    expect(response).to have_http_status(:not_found)
    ENV["DEPLOY_TOKEN"] = nil
    get deploy_status_path
    expect(response).to have_http_status(:not_found)
  end

  it "reads no session: a signed-in browser without the token gets nothing" do
    sign_in_operator
    post deploy_pause_path
    expect(response).to have_http_status(:unauthorized)
  end
end

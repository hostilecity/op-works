require "rails_helper"

# A run's page (P1-RUNS, ACTIVITY-CHANGES; NEW-LOOK).
RSpec.describe "Runs", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def text(selector) = page.at_css(selector)&.text&.squish

  def make_run(**attributes)
    Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", **Run.starter_columns(operator), **attributes)
  end

  def details = page.css("#run_details dt").map(&:text).zip(page.css("#run_details dd").map { _1.text.squish }).to_h

  it "shows a run: what it is doing, its state, what it was given (secrets by name), and its log, following the run live" do
    run = make_run(state: "running", started_at: Time.utc(2026, 12, 21, 6, 10), worker: "console-worker:42", commit_sha: "a1b2c3d4e5f6" + "0" * 28, secret_names: [ "vsphere_password" ])
    RunLog.new(run, secrets: { "vsphere_password" => "hunter22" }).out("connecting with hunter22")
    RunLog.new(run).console("$ terraform plan")
    get run_path(run)
    expect(response).to have_http_status(:ok)
    expect(page.css("h1").map(&:text)).to eq([ "Checking for drift in fleet (Legacy)" ])
    expect(text("title")).to eq("Checking for drift in fleet (Legacy) · Homelab Cloud")
    expect(text("#run_#{run.id}_header")).to eq("Checks and backups Checking for drift in fleet (Legacy) Started by operator@example.com, 21 Dec 06:10 UTC · tenant fleet (Legacy) Legacy Running")
    expect(page.at_css(".back")["href"]).to eq(other_activity_path)
    expect(text("nav[aria-label=Main] a[aria-current=page]")).to eq("Activity")
    expect(page.at_css("#technical_details")["open"]).to be_nil
    expect(details).to include("Job type" => "plan", "Root" => "fleet (Legacy) Legacy", "Secrets, by name" => "vsphere_password", "Commit" => "a1b2c3d4e5f6", "Worker" => "console-worker:42")
    expect(page.css("#run_#{run.id}_log li").map(&:text)).to eq([ "connecting with [vsphere_password]", "$ terraform plan" ])
    expect(response.body).not_to include("hunter22")
    # Two signed Turbo streams: the header and the log.
    expect(page.css("turbo-cable-stream-source").map { _1["signed-stream-name"] }.size).to eq(2)
    expect(page.css("#run_result, #run_change")).to be_empty
  end

  it "shows the result plainly, a long or a many-lined one word for word" do
    run = make_run(job_type: "backup_check", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1" }, state: "succeeded", summary: "Backups are current (pg_dump, newest today).",
                   started_at: 2.minutes.ago, finished_at: 98.seconds.ago, **Run.starter_columns(Audit::SYSTEM))
    get run_path(run)
    expect(text("h1")).to eq("Checked backups on db-1")
    expect(text("#run_facts")).to match(/\AStarted automatically, .+ UTC · took 22 s · tenant fleet/)
    expect(page.css("#run_result h2, #run_result .run-said > *").map(&:text)).to eq([ "Result", "Backups are current", "pg_dump, newest today" ])
    run.update!(summary: "No changes.")
    get run_path(run)
    expect(page.css("#run_result h2, #run_result .run-said > *").map(&:text)).to eq([ "Result", "No changes" ])
    run.update!(summary: "Restored two databases:\napp, billing.")
    get run_path(run)
    expect(page.at_css("#run_result .run-said").text).to eq("Restored two databases:\napp, billing.")
  end

  it "shows why a run failed, a link to an apply's plan, and an empty log plainly" do
    plan = make_run(state: "succeeded")
    run = make_run(job_type: "apply", parameters: { "root" => "legacy/fleet", "plan_run" => plan.id }, state: "failed", failure_reason: "exit_status", exit_status: 1,
                   started_at: 2.minutes.ago, finished_at: 1.minute.ago)
    get run_path(run)
    expect(text("#run_#{run.id}_header")).to include("Didn't finish", "took 1 min", "A command exited with an error")
    expect(details["Failed with"]).to eq("A command exited with an error (exit status 1)")
    expect(page.at_css("a[href='#{run_path(plan)}']").text).to eq("##{plan.id}")
    expect(page.text).to include("Nothing was logged.")
    RunLog.new(run).console("Failed: terraform exited with status 1")
    run.update!(summary: "terraform exited with status 1")
    get run_path(run)
    expect(text("#run_failure")).to eq("terraform exited with status 1")
    expect(page.at_css("#run_result")).to be_nil # said above already
    get run_path(make_run)
    expect(text("#run_#{Run.last.id}_header")).to start_with("Checks and backups Check for drift in fleet (Legacy) Asked for by operator@example.com").and end_with("Queued")
    expect(page.text).to include("The log starts when the worker picks this run up.")
  end

  it "says which change it is part of, that change's step's own run too, with the status its page has" do
    change = ChangeRequest.create!(root: "legacy/fleet", title: "Retire db-1", kind: "retire", state: "rejected", files: [ { "delete" => "tf-config/projects/fleet/instance_db-1.tf" } ], **ChangeRequest.requested_by(operator))
    named = make_run(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => change.id })
    step = make_run(job_type: "volumes", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1" })
    ChangeStep.create!(change_request: change, apply_run: named, run: step, name: "set_up_volume", state: "follows")
    [ named, step ].each do |run|
      get run_path(run)
      expect(text("#run_change")).to eq("Part of Retire db-1 Rejected")
      expect(page.at_css(".back")).to have_attributes(text: "Change ##{change.id}").and(satisfy { _1["href"] == change_request_path(change) })
      expect(details["Run"]).to eq("##{run.id}")
    end
  end

  it "names a released tenant's unassignment run's tenant as plain text: there's no page to link to" do
    run = make_run(job_type: "tenant_unassign", parameters: { "tenant" => "gone", "step" => "unassign" }, root: "gone", state: "succeeded")
    get run_path(run)
    expect(text("h1")).to eq("Unassigned gone's interface")
    expect(details).to include("Tenant" => "gone")
    expect(page.css("main a[href*='/tenants/']")).to be_empty
  end

  it "shows the newest lines of a long log, saying how many earlier ones are hidden, as an accessible log (review R71-12, R71-14)" do
    stub_const("RunsController::LOG_TAIL", 2)
    run = make_run(state: "running", started_at: 1.minute.ago)
    RunLog.new(run).out_lines(%w[one two three four])
    get run_path(run)
    log = page.at_css("#run_#{run.id}_log")
    expect(log.css("li").map(&:text)).to eq(%w[three four])
    expect(log.attributes.transform_values(&:value)).to include("role" => "log", "tabindex" => "0").and(satisfy { !_1.key?("aria-live") })
    expect(page.text).to include("2 earlier lines not shown; the newest 2 are below.")
    expect(page.at_css("[aria-live=polite] #run_#{run.id}_header")).to be_present
  end

  it "has no way to start, change or delete a run from the web, nor from Activity" do
    routes = Rails.application.routes.routes.select { %w[runs activity].include?(_1.defaults[:controller]) }.map { [ _1.verb, _1.defaults[:action] ] }
    expect(routes).to contain_exactly(%w[GET changes], %w[GET other], %w[GET show])
  end

  it "answers 404 for a run that does not exist" do
    get run_path(0)
    expect(response).to have_http_status(:not_found)
  end
end

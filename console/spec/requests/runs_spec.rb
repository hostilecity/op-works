require "rails_helper"

# Activity → Runs and a run's page (P1-RUNS; mockup run.html).
RSpec.describe "Runs", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def make_run(**attributes)
    Run.create!(job_type: "plan", parameters: { "project" => "fleet" }, project: "fleet", **Run.starter_columns(operator), **attributes)
  end

  it "lists the newest runs first on Activity, with their state, starter and duration" do
    older = make_run(state: "succeeded", started_at: 3.minutes.ago, finished_at: 1.minute.ago, created_at: 1.hour.ago)
    newer = make_run(state: "failed", failure_reason: "interrupted", started_at: 30.seconds.ago, finished_at: Time.current)
    get activity_path
    expect(response).to have_http_status(:ok)
    expect(page.at_css("nav[aria-label=Activity] a[aria-current=page]").text).to eq("Runs")
    rows = page.css("tbody tr").map { |tr| tr.css("td").map { _1.text.squish } }
    expect(rows.map(&:first)).to eq([ newer.title, older.title ])
    expect(rows.first).to include("Failed: interrupted", "operator@example.com")
    expect(rows.last).to include("Succeeded", "2m 0s")
    expect(page.at_css("tbody a")["href"]).to eq(run_path(newer))
  end

  it "says how runs will start when there are none" do
    get activity_path
    expect(page.text).to include("Runs start from the pages that need them")
  end

  it "shows a run: its state, what it was given (secrets by name), and its log, following the run live" do
    run = make_run(state: "running", started_at: 1.minute.ago, worker: "console-worker:42", commit_sha: "a1b2c3d4e5f6" + "0" * 28, secret_names: [ "vsphere_password" ])
    RunLog.new(run, secrets: { "vsphere_password" => "hunter22" }).out("connecting with hunter22")
    RunLog.new(run).console("$ terraform plan")
    get run_path(run)
    expect(response).to have_http_status(:ok)
    expect(page.at_css("h1").text).to eq(run.title)
    expect(page.at_css("#run_#{run.id}_header").text.squish).to include("Running", "Started")
    details = page.css("section[aria-labelledby=details_heading] dt").map(&:text).zip(page.css("section[aria-labelledby=details_heading] dd").map { _1.text.squish }).to_h
    expect(details).to include("Job type" => "plan", "Project" => "fleet", "Secrets" => "vsphere_password", "Commit" => "a1b2c3d4e5f6",
                               "Worker" => "console-worker:42", "Started by" => "operator@example.com")
    expect(page.css("#run_#{run.id}_log li").map(&:text)).to eq([ "connecting with [vsphere_password]", "$ terraform plan" ])
    expect(response.body).not_to include("hunter22")
    # Two signed Turbo streams: the header and the log.
    expect(page.css("turbo-cable-stream-source").map { _1["signed-stream-name"] }.size).to eq(2)
  end

  it "shows why a run failed, a link to an apply's plan, and an empty log plainly" do
    plan = make_run(state: "succeeded")
    run = make_run(job_type: "apply", parameters: { "project" => "fleet", "plan_run" => plan.id }, state: "failed", failure_reason: "exit_status", exit_status: 1,
                   started_at: 2.minutes.ago, finished_at: 1.minute.ago)
    get run_path(run)
    expect(page.at_css("#run_#{run.id}_header").text.squish).to include("Failed: exit status", "A command exited with an error (exit status 1).", "took 1m 0s")
    expect(page.at_css("a[href='#{run_path(plan)}']").text).to eq("##{plan.id}")
    expect(page.text).to include("Nothing was logged.")
    get run_path(make_run)
    expect(page.text).to include("The log starts when the worker picks this run up.")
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

  it "has no way to start, change or delete a run from the web" do
    routes = Rails.application.routes.routes.select { %w[runs].include?(_1.defaults[:controller]) }.map { [ _1.verb, _1.defaults[:action] ] }
    expect(routes).to contain_exactly(%w[GET index], %w[GET show])
  end

  it "answers 404 for a run that does not exist" do
    get run_path(0)
    expect(response).to have_http_status(:not_found)
  end
end

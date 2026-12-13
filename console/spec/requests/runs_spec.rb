require "rails_helper"

# Activity → Runs and a run's page (P1-RUNS; mockup run.html).
RSpec.describe "Runs", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  def make_run(**attributes)
    Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", **Run.starter_columns(operator), **attributes)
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
    expect(page.text).to include("Every plan, apply, build and check appears here, with its log.")
    expect(page.css("a[rel=next], a[rel=prev]")).to be_empty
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
    expect(details).to include("Job type" => "plan", "Root" => "fleet (Legacy) Legacy", "Secrets" => "vsphere_password", "Commit" => "a1b2c3d4e5f6",
                               "Worker" => "console-worker:42", "Started by" => "operator@example.com")
    expect(page.css("#run_#{run.id}_log li").map(&:text)).to eq([ "connecting with [vsphere_password]", "$ terraform plan" ])
    expect(response.body).not_to include("hunter22")
    # Two signed Turbo streams: the header and the log.
    expect(page.css("turbo-cable-stream-source").map { _1["signed-stream-name"] }.size).to eq(2)
  end

  it "shows why a run failed, a link to an apply's plan, and an empty log plainly" do
    plan = make_run(state: "succeeded")
    run = make_run(job_type: "apply", parameters: { "root" => "legacy/fleet", "plan_run" => plan.id }, state: "failed", failure_reason: "exit_status", exit_status: 1,
                   started_at: 2.minutes.ago, finished_at: 1.minute.ago)
    get run_path(run)
    expect(page.at_css("#run_#{run.id}_header").text.squish).to include("Failed: exit status", "A command exited with an error (exit status 1).", "took 1m 0s")
    expect(page.at_css("a[href='#{run_path(plan)}']").text).to eq("##{plan.id}")
    expect(page.text).to include("Nothing was logged.")
    get run_path(make_run)
    expect(page.text).to include("The log starts when the worker picks this run up.")
  end

  it "names a released tenant's unassignment run's tenant as plain text: there's no page to link to" do
    run = make_run(job_type: "tenant_unassign", parameters: { "tenant" => "gone", "step" => "unassign" }, root: "gone", state: "succeeded")
    get run_path(run)
    expect(page.at_css("h1").text.squish).to eq("Tenant unassign ##{run.id} · gone")
    details = page.at_css("section[aria-labelledby=details_heading]")
    expect(details.text.squish).to include("Tenant gone")
    expect(details.css("a")).to be_empty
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

  describe "filters (P1-OVERVIEW, FR-1.4; mockup activity.html)" do
    def rows = page.css("tbody tr td:first-child").map { _1.text.squish }

    def instance(tenant, name) = Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true)

    before do
      instance("legacy/fleet", "sandbox")
      instance("legacy/shadetree", "stg-shadetree")
    end

    it "filters by type, state and instance, keeping filters in a short, bookmarkable address" do
      plan = make_run(state: "succeeded")
      failed = make_run(state: "failed", failure_reason: "exit_status")
      check = make_run(job_type: "integration_check", root: nil, parameters: { "provider" => "vsphere" })
      named = make_run(job_type: "service_check", parameters: { "tenant" => "legacy/fleet", "instance" => "sandbox" })
      other = make_run(root: "legacy/shadetree", parameters: { "root" => "legacy/shadetree" })
      get activity_path(type: "plan")
      expect(rows).to eq([ other, failed, plan ].map(&:title))
      get activity_path(type: "plan", state: "failed")
      expect(rows).to eq([ failed.title ])
      get activity_path(instance: "legacy/fleet/sandbox")
      expect(rows).to eq([ named, failed, plan ].map(&:title))
      expect(page.at_css("select#instance option[selected]").text).to eq("sandbox (fleet (Legacy))")
      get activity_path(type: "integration_check")
      expect(rows).to eq([ check.title ])
      get activity_path(type: "plan", instance: "", state: "")
      expect(response).to redirect_to("/activity?type=plan")
    end

    it "ignores values it doesn't know, and says when nothing matches, with a Clear link" do
      make_run(state: "succeeded")
      get activity_path(tenant: "nowhere") # an unknown tenant would mean every one: said, as on Instances (PROJECT-PAGES)
      expect(response).to redirect_to(activity_path)
      expect(flash[:alert]).to eq("There is no tenant nowhere.")
      get activity_path(type: "rm -rf", state: "gone", instance: "legacy/fleet/nobody")
      expect(rows.size).to eq(1)
      expect(%w[type instance state].map { page.css("select##{_1} option[selected]").size }).to eq([ 0, 0, 0 ])
      expect(page.css("main a").map(&:text)).not_to include("Clear")
      get activity_path(state: "cancelled")
      expect(page.text).to include("No runs match these filters.")
      expect(page.css("main a").map(&:text)).to include("Clear")
      get activity_path(type: [ "plan" ])
      expect(rows.size).to eq(1)
    end

    it "filters by its own Tenant select: its runs and its instances only, and Clear clears it (PROJECT-PAGES)" do
      make_run
      shadetree = make_run(root: "legacy/shadetree", parameters: { "root" => "legacy/shadetree" })
      get activity_path(tenant: "legacy/shadetree", state: "queued")
      expect(rows).to eq([ shadetree.title ])
      expect(page.css("select#instance option").map(&:text)).to eq([ "Any instance", "stg-shadetree" ])
      expect(page.at_css("input[type=hidden][name=tenant]")).to be_nil
      expect(page.at_css("select#tenant option[selected]")["value"]).to eq("legacy/shadetree")
      expect(page.css("select#tenant option").map(&:text)).to eq([ "All tenants", "fleet (Legacy)", "homealert (Legacy)", "platform (Legacy)", "shadetree (Legacy)" ])
      expect(page.css("form#run_filters a[href='/activity']").map(&:text)).to eq([ "Clear" ])
      get activity_path(tenant: "legacy/shadetree")
      expect(page.css("form#run_filters a[href='/activity']").map(&:text)).to eq([ "Clear" ]) # the tenant alone is a filter now
    end

    it "pages 50 at a time, newer and older, keeping the filters, and refreshes when a run changes" do
      base = 2.hours.ago
      runs = Array.new(RunList::PER_PAGE + 3) { |i| make_run(created_at: base + i.minutes) }
      get activity_path(type: "plan")
      expect(rows.size).to eq(RunList::PER_PAGE)
      older = page.at_css("a[rel=next]")["href"]
      expect(older).to start_with("/activity?before=").and include("type=plan")
      get older
      expect(rows).to eq(runs.first(3).reverse.map(&:title))
      get page.at_css("a[rel=prev]")["href"]
      expect(rows.first).to eq(runs.last.title)
      expect(page.css("turbo-cable-stream-source").size).to eq(1)
      expect(page.css("meta[name^='turbo-refresh']").to_h { [ _1["name"], _1["content"] ] }).to eq("turbo-refresh-method" => "morph", "turbo-refresh-scroll" => "preserve")
    end
  end
end

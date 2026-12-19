require "rails_helper"

# A VM's GitHub runner tab (SERVICE-TABS-RUNNER, RUNNER-REGISTRATION-SCOPE, FR-4.2; mockup services-v3-runner-registered.html):
# the read's age with Refresh, the tiles, each runner's status and current job, the last jobs of every runner with
# their repository and runner, the Registration card with Change registration and Restart runners, About with Remove,
# and Restart runners' confirmed run. Drawn on a tenant of its own, as the mockup, with generic example names.
RSpec.describe "GitHub runner tab", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let!(:tenant) { new_tenant!("runner", posture: "public", state: "ready", interface_identifier: "opt9", root_written: true) }
  let!(:vm) { Instance.create!(tenant: "runner", name: "runner", address: "module.runner", in_git: true, in_state: true, power_state: "on", family: "debian13") }
  let(:inputs) { { "target" => "org:example-org", "runners" => 3, "labels" => %w[deploy], "user" => "runner" } }
  let(:now) { Time.zone.parse("2026-12-16 14:03:00 UTC") }

  def runner(name, active: "active", worker: nil, job: nil, registered: true)
    { "name" => name, "service" => "actions.runner.#{name}.service", "registered" => registered, "active_state" => active, "sub_state" => active == "active" ? "running" : "dead",
      "active_since" => "2026-12-09T10:00:00Z", "worker_seconds" => worker, "job" => job }
  end

  let(:vm_read) do
    { "runners" => [ runner("runner-1", worker: 185, job: "deploy"), runner("runner-2", worker: 70, job: "test"), runner("runner-3") ], "others" => [],
      "target" => "org:example-org", "count" => 3, "labels" => %w[deploy], "version" => "2.338.0", "user" => "runner",
      "work_bytes" => 31 * (1024**3), "disk_used" => 31 * (1024**3), "disk_size" => 80 * (1024**3), "disk_limit" => 80, "docker" => "active" }
  end

  def job(id, conclusion, started, took, status: "completed", name: "deploy", workflow: "Deploy", repository: "example-org/web-app", runner: "runner-1")
    started = now - started
    { "id" => id, "run" => "#{800 + id}/1", "run_number" => 800 + id, "repository" => repository, "runner" => runner, "workflow" => workflow, "name" => name,
      "branch" => "main", "sha" => "3e1f0c2aa", "event" => "push", "status" => status, "conclusion" => conclusion, "started_at" => started.iso8601,
      "completed_at" => (took && (started + took).iso8601), "url" => "https://github.com/#{repository}/actions/runs/#{800 + id}/job/#{id}" }
  end

  let(:jobs) do
    [ job(8, nil, 3.minutes, nil, status: "in_progress"), job(9, nil, 70.seconds, nil, status: "in_progress", workflow: "CI", name: "test", repository: "example-org/api", runner: "runner-2"),
      job(6, "success", 3.hours, 400, runner: "runner-3"), job(5, "success", 5.hours, 358), job(4, "failure", 20.hours, 125, repository: "example-org/api", runner: "runner-2"),
      job(3, "success", 22.hours, 372), job(2, "cancelled", 3.days, 60), job(1, "success", 9.days, 300) ]
  end

  before do
    travel_to(now)
    StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
    InstanceService.create!(tenant: "runner", name: "runner", state: "generated", services: { "docker" => {}, "github_runner" => inputs }, commit_sha: "a" * 40, synced_at: now)
  end

  def page = Nokogiri::HTML(response.body)

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def tiles = page.css(".rn-tile").map { |tile| tile.css("span.l, span.v, span.s").map { _1.text.squish } }

  def card = page.at_css("#runner_card .pg-kv").css("dt, dd").map { _1.text.squish }.each_slice(2).to_h

  def cells(row) = row.css("td").map { |cell| cell.xpath(".//text()").map(&:text).join(" ").squish }

  def runners = page.css("#runner_runners tbody tr").map { cells(_1) }

  def rows = page.css("#runner_jobs tbody tr").map { cells(_1) }

  def run!(job_type, state, summary: nil, failure_reason: nil)
    Run.create!(job_type:, parameters: { "tenant" => "runner", "instance" => "runner" }, root: "runner", state:, summary:, failure_reason:, **Run.starter_columns(Audit::SYSTEM))
  end

  def read!(state, vm: vm_read, jobs: self.jobs, read_at: now - 2.minutes, jobs_read_at: read_at, jobs_note: nil)
    RunnerRead.create!(tenant: "runner", name: "runner", run: run!("runner_read", "succeeded"), state:, vm:, jobs:, read_at:, jobs_read_at:, jobs_note:)
  end

  def integrations!
    Integration.transaction do
      Integration.for("vm_access").change!(settings: { user: "admin" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator)
      Integration.for("github").change!(settings: { repository: "example-org/infra" }, secret: "github_pat_#{'g' * 40}", actor: operator)
    end
  end

  it "shows the registration once, each runner's status and job, and every runner's last jobs with their repository" do
    read = read!("busy")
    get instance_path(vm, tab: "github_runner")
    dump("runner-registered")
    expect(page.css("nav[aria-label] a.tab-link").map { _1.text.squish }).to eq([ "Overview", "Services", "Docker", "GitHub Actions runner", "Settings" ])
    expect(page.at_css("#runner_asof").text.squish).to eq("As of 16 Dec 14:01 UTC: status from the instance, jobs from GitHub, read by run ##{read.run_id}. Read every 5 minutes. Refresh")
    expect(tiles).to eq([ [ "Runners", "3", "2 busy, 1 online" ], [ "Running jobs", "2", "Longest 3 min 5 s" ], [ "Jobs, last 7 days", "5", "1 failed, 1 cancelled" ],
                          [ "Work folders", "31 GB", "39% of the disk; cleaned at 80%" ] ])
    expect(runners).to eq([ [ "runner-1", "Busy", "Deploy / deploy example-org/web-app", "Running 3 min 5 s" ], [ "runner-2", "Busy", "CI / test example-org/api", "Running 1 min 10 s" ],
                            [ "runner-3", "Online", "—", "" ] ])
    expect(rows).to eq([
      [ "CI / test example-org/api", "runner-2", "Running", "1 min 10 s", "Started 16 Dec 14:01 UTC", "On GitHub" ],
      [ "Deploy / deploy example-org/web-app", "runner-1", "Running", "3 min", "Started 16 Dec 14:00 UTC", "On GitHub" ],
      [ "Deploy / deploy example-org/web-app", "runner-3", "Succeeded", "6 min 40 s", "16 Dec 11:09 UTC", "On GitHub" ],
      [ "Deploy / deploy example-org/web-app", "runner-1", "Succeeded", "5 min 58 s", "16 Dec 09:08 UTC", "On GitHub" ],
      [ "Deploy / deploy example-org/api", "runner-2", "Failed", "2 min 5 s", "15 Dec 18:05 UTC", "On GitHub" ],
      [ "Deploy / deploy example-org/web-app", "runner-1", "Succeeded", "6 min 12 s", "15 Dec 16:09 UTC", "On GitHub" ],
      [ "Deploy / deploy example-org/web-app", "runner-1", "Cancelled", "1 min", "13 Dec 14:04 UTC", "On GitHub" ]
    ]) # the job from 9 days ago is past the week
    expect(page.at_css("#runner_jobs .pg-sec-h a")["href"]).to eq("https://github.com/organizations/example-org/settings/actions/runners")
    expect(card).to eq("Registered to" => "Organization example-org", "Runners" => "3", "Labels" => "self-hosted, Linux, X64, deploy", "Version" => "2.338.0",
                       "Runs as" => "runner", "Docker" => "Available to jobs")
    expect(page.at_css("#runner_card dd a")["href"]).to eq("https://github.com/example-org")
    expect(page.at_css("#edit_github_runner")["href"]).to eq(instance_path(vm, tab: "github_runner", edit: "github_runner"))
    expect(page.at_css("#restart_runner")).to have_attributes(text: "Restart runners").and(satisfy { _1["href"] == instance_path(vm, tab: "github_runner", restart: "runner") })
    expect(page.at_css("#remove_github_runner")).to have_attributes(text: "Remove GitHub runner")
    expect(page.css("h2").map(&:text).uniq).to eq([ "Needs you", "Runners", "Last jobs", "Registration", "About" ])
    expect(page.text).not_to include("VM")
  end

  it "shows a repository's runners, a job GitHub doesn't list yet, and Docker as the VM has it" do
    InstanceService.update_all(services: { "github_runner" => inputs.merge("target" => "repo:jane-doe/side-project", "runners" => 1) })
    read!("busy", vm: vm_read.merge("runners" => [ runner("runner-1", worker: 40, job: "build") ], "docker" => "inactive"), jobs: [])
    get instance_path(vm, tab: "github_runner")
    dump("runner-repository")
    expect(card.values_at("Registered to", "Runners", "Docker")).to eq([ "Repository jane-doe/side-project", "1", "Installed, not running" ])
    expect(page.at_css("#runner_jobs .pg-sec-h a")["href"]).to eq("https://github.com/jane-doe/side-project/actions")
    expect(runners).to eq([ [ "runner-1", "Busy", "build", "Running 40 s" ] ])
    expect(tiles.first(2)).to eq([ [ "Runners", "1", "1 busy" ], [ "Running jobs", "1", "Longest 40 s" ] ])
    expect(page.at_css("#runner_jobs").text).to include("No jobs on these runners in the last 7 days.")

    RunnerRead.delete_all
    read!("online", vm: vm_read.merge("runners" => [ runner("runner-1", worker: 9) ], "docker" => "not_for_jobs"), jobs: [])
    get instance_path(vm, tab: "github_runner")
    expect(runners.first[2]).to eq("A job")
    expect(card["Docker"]).to eq("Installed, not available to jobs") # RUNNER-DOCKER-OPTIONAL: docker isn't in its services
    RunnerRead.update_all(vm: vm_read.merge("runners" => [ runner("runner-1") ], "docker" => "not_installed"))
    get instance_path(vm, tab: "github_runner")
    expect(tiles[1]).to eq([ "Running jobs", "0", "Waiting for jobs" ])
    expect(card["Docker"]).to eq("Not installed")
  end

  it "shows offline runners, other runner services, and an unreachable or failed read" do
    read!("offline", vm: vm_read.merge("runners" => [ runner("runner-1", active: "failed"), runner("runner-2", registered: false) ], "others" => [ "actions.runner.example-org.lb.service" ]))
    get instance_path(vm, tab: "github_runner")
    dump("runner-offline")
    expect(runners.map { _1.first(2) }).to eq([ %w[runner-1 Offline], %w[runner-2 Offline] ])
    expect(tiles.first).to eq([ "Runners", "2", "2 offline" ])
    expect(page.at_css("#runner_others").text).to eq("Not the role's: actions.runner.example-org.lb.service")

    RunnerRead.update_all(state: "unreachable", read_at: now - 20.minutes)
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_asof").text).to include("Older than 15 minutes.", "The instance couldn't be reached.")
    RunnerRead.update_all(state: "failed", vm: vm_read.merge("runners" => []))
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_asof").text).to include("The last read failed.")
    expect(page.at_css("#runner_runners").text).to include("No runner service on the instance.")
    expect(tiles.first).to eq([ "Runners", "0", "None on the instance" ])
  end

  it "says when nothing was read yet, a read is on its way, or GitHub's jobs couldn't be read" do
    get instance_path(vm, tab: "github_runner")
    dump("runner-unread")
    expect(page.at_css("#runner_asof").text.squish).to eq("Not read yet. Read every 5 minutes. Refresh")
    expect(tiles).to eq([ [ "Runners", "—", "Not read yet" ], [ "Running jobs", "—", "" ], [ "Jobs, last 7 days", "—", "Not read from GitHub" ], [ "Work folders", "—", "" ] ])
    expect(card.values_at("Registered to", "Runners", "Version", "Docker")).to eq([ "Organization example-org", "3", "—", "—" ])
    expect(page.at_css("#runner_runners").text).to include("Not read yet.")
    expect(page.at_css("#runner_jobs").text).to include("No jobs read from GitHub yet.")

    reading = run!("runner_read", "running")
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_asof").text.squish).to include("Reading now: Runner read ##{reading.id}.")
    expect(page.at_css("#refresh_runner")["disabled"]).to eq("disabled")
    expect(page.css("turbo-cable-stream-source").map { _1["signed-stream-name"] }.compact.size).to eq(2) # instances and runs

    reading.update!(state: "succeeded")
    read!("online", jobs: [], jobs_read_at: nil, jobs_note: "Set up the GitHub integration to read the runners' jobs.")
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_jobs_note").text).to eq("Set up the GitHub integration to read the runners' jobs.")
    expect(tiles[2]).to eq([ "Jobs, last 7 days", "—", "Not read from GitHub" ])

    InstanceService.update_all(services: { "github_runner" => { "runners" => 1 } })
    get instance_path(vm, tab: "github_runner")
    expect(card.values_at("Registered to", "Labels", "Runs as")).to eq([ "—", "self-hosted, Linux, X64", "runner" ]) # the read's user
    expect(page.at_css("#runner_jobs .pg-sec-h a")).to be_nil
  end

  it "shows a job's other results and states, and a link only to GitHub" do
    others = [ job(11, "timed_out", 1.hour, 3700), job(12, "skipped", 2.hours, 0), job(13, "action_required", 3.hours, 30), job(14, "stale", 4.hours, 30),
               job(15, nil, 5.hours, nil, status: "queued"), job(16, nil, 6.hours, 30).merge("url" => nil, "repository" => "", "runner" => nil),
               job(17, nil, 7.hours, 30, status: "waiting").merge("started_at" => nil) ]
    read!("online", jobs: others)
    get instance_path(vm, tab: "github_runner")
    expect(rows.map { _1.values_at(1, 2, 3, 4, 5) }).to eq([
      [ "runner-1", "Timed out", "1 h 1 min", "16 Dec 14:04 UTC", "On GitHub" ], [ "runner-1", "Skipped", "0 s", "16 Dec 12:03 UTC", "On GitHub" ],
      [ "runner-1", "Action required", "30 s", "16 Dec 11:03 UTC", "On GitHub" ], [ "runner-1", "Stale", "30 s", "16 Dec 10:03 UTC", "On GitHub" ],
      [ "runner-1", "Queued", "—", "—", "On GitHub" ], [ "—", "Not known", "30 s", "16 Dec 08:03 UTC", "" ]
    ])
    expect(rows.last.first).to eq("Deploy / deploy")
  end

  it "refreshes and restarts the runners as worker runs, the restart confirmed in its dialog, and shows a restart on its way or failed" do
    read!("busy")
    post refresh_runner_instance_path(vm)
    expect(response).to redirect_to(instance_path(vm, tab: "github_runner"))
    expect(flash[:alert]).to eq("Set up Instance access and GitHub in Settings, Integrations first.")
    integrations!
    expect { post refresh_runner_instance_path(vm) }.to change(Run, :count).by(1)
    expect(flash[:notice]).to eq("Reading runner's runner.")
    expect(Run.last).to have_attributes(job_type: "runner_read", parameters: { "tenant" => "runner", "instance" => "runner" }, started_by_type: "operator")
    post refresh_runner_instance_path(vm)
    expect(flash[:notice]).to eq("A read of runner's runner is already on its way.")

    get instance_path(vm, tab: "github_runner", restart: "runner")
    dump("runner-restart")
    dialog = page.at_css("dialog#service_dialog")
    expect(dialog.at_css("#service_dialog_title").text).to eq("Restart the runners on runner?")
    expect(dialog.at_css(".svc-db").text.squish).to eq("Each runner restarts after its running job, up to 30 minutes. runner-1 and runner-2 are running one now.")
    expect(dialog.at_css("form")["action"]).to eq(restart_runner_instance_path(vm))
    RunnerRead.update_all(vm: vm_read.merge("runners" => [ runner("runner-1", worker: 5) ]))
    get instance_path(vm, tab: "github_runner", restart: "runner")
    expect(page.at_css("dialog .svc-db").text.squish).to end_with("runner-1 is running one now.")

    expect { post restart_runner_instance_path(vm) }.to change(Run, :count).by(1)
    expect(flash[:notice]).to eq("Restarting runner's runners, each once its job ends.")
    restart = Run.last
    expect(restart).to have_attributes(job_type: "runner_restart", started_by_type: "operator")
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_restarting").text.squish).to eq("Restarting each runner once its job ends: Runner restart ##{restart.id}")
    expect(page.at_css("#restart_runner")).to be_nil

    restart.update!(state: "failed", failure_reason: "refused", summary: "runner-1 still ran a job after 30 minutes, so it wasn't restarted; runner-2 was. Retry once its job ends.")
    get instance_path(vm, tab: "github_runner")
    dump("runner-restart-failed")
    expect(page.at_css("#runner_restart_failed").text.squish).to eq(
      "The last restart failed: runner-1 still ran a job after 30 minutes, so it wasn't restarted; runner-2 was. Retry once its job ends. Runner restart ##{restart.id}"
    )
    expect(page.at_css("#restart_runner").text).to eq("Retry restart")
    restart.update!(summary: nil)
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_restart_failed").text).to include(restart.failure_text)
    RunnerRead.delete_all
    get instance_path(vm, tab: "github_runner", restart: "runner")
    expect(page.at_css("dialog .svc-db").text.squish).to eq("Each runner restarts after its running job, up to 30 minutes.")

    InstanceService.update_all(services: { "docker" => {} })
    post restart_runner_instance_path(vm)
    expect(flash[:alert]).to eq("runner has no GitHub runner on main.")
  end

  it "says why Remove can't open a change while another is open" do
    change = ChangeRequest.create!(root: "runner", title: "Services on runner", kind: "services", state: "waiting_for_approval", target_path: Generated::ServicesFile.path_for("runner", "runner"),
                                   files: [ { "services" => { "name" => "runner", "services" => { "docker" => {}, "github_runner" => inputs.merge("runners" => 2) } } } ], **ChangeRequest.requested_by(operator))
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_about").text.squish).to include("Change ##{change.id} for runner's services is still open. Open change ##{change.id}")
  end

  it "has no runner tab on a VM without the runner" do
    InstanceService.update_all(services: { "docker" => {} })
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_tiles")).to be_nil
  end
end

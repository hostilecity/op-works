require "rails_helper"

# A VM's GitHub runner tab (SERVICE-TABS-RUNNER, FR-4.2; mockup services-v3-runner.html): the read's age with Refresh,
# status (online, busy, offline, unreachable, or not known after a failed read), the current job, the last week's jobs
# from GitHub, the Runner card with Restart runner, and its confirmed run. Drawn on a tenant of its own, as the mockup.
RSpec.describe "GitHub runner tab", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let!(:tenant) { new_tenant!("runner", posture: "public", state: "ready", interface_identifier: "opt9", root_written: true) }
  let!(:vm) { Instance.create!(tenant: "runner", name: "runner", address: "module.runner", in_git: true, in_state: true, power_state: "on", family: "debian13") }
  let(:runner) { { "repository" => "hostilecity/op-works", "labels" => %w[op-works-deploy] } }
  let(:now) { Time.zone.parse("2026-12-16 14:03:00 UTC") }
  let(:vm_read) do
    { "service" => "actions.runner.hostilecity-op-works.runner.service", "registered" => true, "load_state" => "loaded", "active_state" => "active",
      "sub_state" => "running", "active_since" => "2026-12-09T10:00:00Z", "worker_seconds" => nil, "job" => nil, "runner_name" => "runner",
      "repository" => "hostilecity/op-works", "labels" => %w[op-works-deploy], "version" => "2.338.0", "user" => "runner",
      "work_bytes" => 24 * (1024**3), "disk_used" => 25 * (1024**3), "disk_size" => 80 * (1024**3), "disk_limit" => 80, "docker" => "active" }
  end

  def job(id, conclusion, started, took, status: "completed", name: "deploy", sha: "3e1f0c2aa")
    started = now - started
    { "id" => id, "run" => "#{800 + id}/1", "run_number" => 800 + id, "workflow" => "Deploy", "name" => name, "branch" => "main", "sha" => sha, "event" => "push",
      "status" => status, "conclusion" => conclusion, "started_at" => started.iso8601, "completed_at" => (took && (started + took).iso8601),
      "url" => "https://github.com/hostilecity/op-works/actions/runs/#{800 + id}/job/#{id}" }
  end

  let(:jobs) do
    [ job(6, "success", 3.hours, 400), job(5, "success", 5.hours, 358), job(4, "failure", 20.hours, 125), job(3, "success", 22.hours, 372),
      job(2, "cancelled", 3.days, 60), job(1, "success", 9.days, 300) ]
  end

  before do
    travel_to(now)
    StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
    InstanceService.create!(tenant: "runner", name: "runner", state: "generated", services: { "docker" => {}, "github_runner" => runner }, commit_sha: "a" * 40, synced_at: now)
  end

  def page = Nokogiri::HTML(response.body)

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def tiles = page.css(".rn-tile").map { |tile| tile.css("span.l, span.v, span.s").map { _1.text.squish } }

  def card = page.at_css("#runner_card .svc-dl").css("dt, dd").map { _1.text.squish }.each_slice(2).to_h

  def rows = page.css("#runner_jobs tbody tr").map { |row| row.css("td").map { _1.text.squish } }

  def run!(job_type, state, summary: nil, failure_reason: nil)
    Run.create!(job_type:, parameters: { "tenant" => "runner", "instance" => "runner" }, root: "runner", state:, summary:, failure_reason:, **Run.starter_columns(Audit::SYSTEM))
  end

  def read!(state, vm: vm_read, jobs: self.jobs, read_at: now - 2.minutes, jobs_read_at: read_at, jobs_note: nil)
    RunnerRead.create!(tenant: "runner", name: "runner", run: run!("runner_read", "succeeded"), state:, vm:, jobs:, read_at:, jobs_read_at:, jobs_note:)
  end

  def integrations!
    Integration.transaction do
      Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator)
      Integration.for("github").change!(settings: { repository: "hostilecity/op-works" }, secret: "github_pat_#{'g' * 40}", actor: operator)
    end
  end

  it "shows a busy runner: its job from the VM and GitHub, the last week's jobs, the Runner card and About" do
    read = read!("busy", vm: vm_read.merge("worker_seconds" => 185, "job" => "deploy"), jobs: [ job(7, nil, 3.minutes, nil, status: "in_progress"), *jobs ])
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_jobs h2 + a")).to be_nil # no GitHub integration: no link to it
    integrations!
    get instance_path(vm, tab: "github_runner")
    dump("runner-busy")
    expect(page.css("nav[aria-label] a.tab-link").map { _1.text.squish }).to eq([ "Overview", "Services", "Docker", "GitHub Actions runner", "Settings" ])
    expect(page.at_css("#runner_asof").text.squish).to eq("As of 16 Dec 14:01 UTC: status from the instance, jobs from GitHub, read by run ##{read.run_id}. Read every 5 minutes. Refresh")
    expect(page.at_css("#runner_read_run")["href"]).to eq(run_path(read.run_id)) # its run, listed in Activity or not (FR-1.4)
    expect(tiles).to eq([ [ "Status", "Busy", "Online since 9 Dec" ], [ "Current job", "Deploy / deploy", "Running 3 min 5 s" ],
                          [ "Jobs, last 7 days", "5", "1 failed, 1 cancelled" ], [ "Work folder", "24 GB", "31% of the disk used; cleaned at 80%" ] ])
    expect(page.at_css("#runner_job .svc-dl").css("dt, dd").map { _1.text.squish }).to eq([ "Job", "Deploy, job deploy · run 807 on GitHub", "Ref", "main @ 3e1f0c2",
                                                                                         "Started", "16 Dec 14:00 UTC, by push" ])
    expect(rows).to eq([
      [ "Deploy / deploy", "main @ 3e1f0c2", "Running", "3 min", "Started 16 Dec 14:00 UTC", "On GitHub" ],
      [ "Deploy / deploy", "main @ 3e1f0c2", "Succeeded", "6 min 40 s", "16 Dec 11:09 UTC", "On GitHub" ],
      [ "Deploy / deploy", "main @ 3e1f0c2", "Succeeded", "5 min 58 s", "16 Dec 09:08 UTC", "On GitHub" ],
      [ "Deploy / deploy", "main @ 3e1f0c2", "Failed", "2 min 5 s", "15 Dec 18:05 UTC", "On GitHub" ],
      [ "Deploy / deploy", "main @ 3e1f0c2", "Succeeded", "6 min 12 s", "15 Dec 16:09 UTC", "On GitHub" ],
      [ "Deploy / deploy", "main @ 3e1f0c2", "Cancelled", "1 min", "13 Dec 14:04 UTC", "On GitHub" ]
    ]) # the job from 9 days ago is past the week
    expect(page.at_css("#runner_jobs h2 + a")["href"]).to eq("https://github.com/hostilecity/op-works/actions") # the integration's repository, not the VM's
    expect(card).to eq("Name" => "runner", "Repository" => "hostilecity/op-works", "Labels" => "self-hosted Linux X64 op-works-deploy", "Version" => "2.338.0",
                       "Runs as" => "runner", "Docker" => "Available to jobs")
    expect(page.at_css("#restart_runner")["href"]).to eq(instance_path(vm, tab: "github_runner", restart: "runner"))
    expect(page.text).to include("Changing labels or the repository means removing the registration in GitHub and installing again with a new token.")
    expect(page.at_css("#remove_github_runner")).to be_present # About, from SERVICES-MARKETPLACE
    expect(page.css("h2").map(&:text).uniq).to eq([ "Needs you", "Current job", "Last jobs", "Runner", "About" ]) # the bell, then the tab: no Actions card (owner, 2026-12-16)
  end

  it "shows an online runner, a job GitHub doesn't list yet, and Docker as the VM has it" do
    read!("online", vm: vm_read.merge("docker" => "not_installed"))
    get instance_path(vm, tab: "github_runner")
    dump("runner-online")
    expect(tiles.first(2)).to eq([ [ "Status", "Online", "Online since 9 Dec" ], [ "Current job", "None", "Waiting for a job" ] ])
    expect(page.at_css("#runner_job").text).to include("No job is running.")
    expect(card["Docker"]).to eq("Not installed")

    RunnerRead.delete_all
    read!("busy", vm: vm_read.merge("worker_seconds" => 40, "job" => "build", "docker" => "inactive"), jobs: [])
    get instance_path(vm, tab: "github_runner")
    expect(tiles[1]).to eq([ "Current job", "build", "Running 40 s" ])
    expect(page.at_css("#runner_job .svc-dl").css("dt, dd").map { _1.text.squish }).to eq([ "Job", "build", "Running", "40 s · GitHub doesn't list it yet" ])
    expect(page.at_css("#runner_jobs").text).to include("No jobs on this runner in the last 7 days.")
    expect(card["Docker"]).to eq("Installed, not running")

    RunnerRead.delete_all
    read!("online", vm: vm_read.merge("docker" => "not_for_jobs"))
    get instance_path(vm, tab: "github_runner")
    expect(card["Docker"]).to eq("Installed, not available to jobs") # RUNNER-DOCKER-OPTIONAL: docker isn't in its services
    expect(page.text).not_to match(/Docker is (needed|required)/)
  end

  it "shows offline, saying why: the service stopped, the runner not registered or installed, the VM unreachable" do
    read!("offline", vm: vm_read.merge("active_state" => "failed", "sub_state" => "failed"))
    get instance_path(vm, tab: "github_runner")
    dump("runner-offline")
    expect(tiles.first).to eq([ "Status", "Offline", "Its service is failed" ])
    { { "active_state" => "inactive", "sub_state" => "dead" } => "Its service is inactive (dead)", { "active_state" => nil, "sub_state" => nil } => "Its service is not known",
      { "registered" => false } => "The runner isn't registered", { "service" => nil } => "The runner isn't installed" }.each do |changed, said|
      RunnerRead.update_all(vm: vm_read.merge(changed))
      get instance_path(vm, tab: "github_runner")
      expect(tiles.first).to eq([ "Status", "Offline", said ])
    end

    RunnerRead.update_all(state: "unreachable", read_at: now - 20.minutes)
    get instance_path(vm, tab: "github_runner")
    dump("runner-unreachable")
    expect(tiles.first).to eq([ "Status", "Offline", "The instance couldn't be reached" ])
    expect(page.at_css("#runner_asof").text).to include("Older than 15 minutes.")
    expect(card["Name"]).to eq("runner") # what the read before it found
    RunnerRead.update_all(state: "failed")
    get instance_path(vm, tab: "github_runner")
    expect(tiles.first).to eq([ "Status", "Not known", "The last read failed" ])
  end

  it "says when nothing was read yet, a read is on its way, or GitHub's jobs couldn't be read" do
    get instance_path(vm, tab: "github_runner")
    dump("runner-unread")
    expect(page.at_css("#runner_asof").text.squish).to eq("Not read yet. Read every 5 minutes. Refresh")
    expect(tiles).to eq([ [ "Status", "Not read yet", "Read every 5 minutes" ], [ "Current job", "None", "" ], [ "Jobs, last 7 days", "—", "Not read from GitHub" ], [ "Work folder", "—", "" ] ])
    expect(card.values.uniq).to eq([ "—" ])
    expect(page.at_css("#runner_jobs").text).to include("No jobs read from GitHub yet.")

    reading = run!("runner_read", "running")
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_asof").text.squish).to include("Reading now: Runner read ##{reading.id}.")
    expect(page.at_css("#refresh_runner")["disabled"]).to eq("disabled")
    expect(page.css("turbo-cable-stream-source").map { _1["signed-stream-name"] }.compact.size).to eq(2) # instances and runs

    reading.update!(state: "succeeded")
    read!("online", jobs: [], jobs_read_at: nil, jobs_note: "Jobs are read for hostilecity/op-works only, the GitHub integration's repository; this runner serves hostilecity/other.")
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_jobs_note").text).to eq("Jobs are read for hostilecity/op-works only, the GitHub integration's repository; this runner serves hostilecity/other.")
    expect(tiles[2]).to eq([ "Jobs, last 7 days", "—", "Not read from GitHub" ])
  end

  it "shows a job's other results and states, and a link only to GitHub" do
    others = [ job(11, "timed_out", 1.hour, 3700), job(12, "skipped", 2.hours, 0), job(13, "action_required", 3.hours, 30), job(14, "stale", 4.hours, 30),
               job(15, nil, 5.hours, nil, status: "queued"), job(16, nil, 6.hours, 30).merge("url" => nil, "branch" => "", "sha" => ""), job(17, nil, 7.hours, 30, status: "waiting").merge("started_at" => nil) ]
    read!("online", jobs: others)
    get instance_path(vm, tab: "github_runner")
    expect(rows.map { _1.values_at(1, 2, 3, 4, 5) }).to eq([
      [ "main @ 3e1f0c2", "Timed out", "1 h 1 min", "16 Dec 14:04 UTC", "On GitHub" ], [ "main @ 3e1f0c2", "Skipped", "0 s", "16 Dec 12:03 UTC", "On GitHub" ],
      [ "main @ 3e1f0c2", "Action required", "30 s", "16 Dec 11:03 UTC", "On GitHub" ], [ "main @ 3e1f0c2", "Stale", "30 s", "16 Dec 10:03 UTC", "On GitHub" ],
      [ "main @ 3e1f0c2", "Queued", "—", "—", "On GitHub" ], [ "—", "Not known", "30 s", "16 Dec 08:03 UTC", "" ]
    ])
  end

  it "refreshes and restarts the runner as worker runs, the restart confirmed in its dialog, and shows a restart on its way or failed" do
    read!("busy", vm: vm_read.merge("worker_seconds" => 185, "job" => "deploy"), jobs: [ job(7, nil, 3.minutes, nil, status: "in_progress") ])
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
    expect(dialog.at_css("#service_dialog_title").text).to eq("Restart the runner on runner?")
    expect(dialog.text.squish).to include("A job is running now: Deploy / deploy. The restart waits for it.", "If a job still runs then, nothing is restarted")
    expect(dialog.at_css("form")["action"]).to eq(restart_runner_instance_path(vm))

    expect { post restart_runner_instance_path(vm) }.to change(Run, :count).by(1)
    expect(flash[:notice]).to eq("Restarting runner's runner once its current job ends.")
    restart = Run.last
    expect(restart).to have_attributes(job_type: "runner_restart", started_by_type: "operator")
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_restarting").text.squish).to eq("Restarting once the current job ends: Runner restart ##{restart.id}")
    expect(page.at_css("#restart_runner")).to be_nil

    restart.update!(state: "failed", failure_reason: "refused", summary: "A job was still running after 30 minutes, so the runner wasn't restarted. Retry once it ends.")
    get instance_path(vm, tab: "github_runner")
    dump("runner-restart-failed")
    expect(page.at_css("#runner_restart_failed").text.squish).to eq(
      "The last restart failed: A job was still running after 30 minutes, so the runner wasn't restarted. Retry once it ends. Runner restart ##{restart.id}"
    )
    expect(page.at_css("#restart_runner").text).to eq("Retry restart")
    restart.update!(summary: nil)
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_restart_failed").text).to include(restart.failure_text)

    InstanceService.update_all(services: { "docker" => {} })
    post restart_runner_instance_path(vm)
    expect(flash[:alert]).to eq("runner has no GitHub runner on main.")
  end

  it "has no runner tab on a VM without the runner" do
    InstanceService.update_all(services: { "docker" => {} })
    get instance_path(vm, tab: "github_runner")
    expect(page.at_css("#runner_tiles")).to be_nil
  end
end

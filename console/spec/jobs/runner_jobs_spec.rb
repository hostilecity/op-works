require "rails_helper"

# The GitHub runner's read and restart (SERVICE-TABS-RUNNER, FR-4.2) against stand-ins for git, ansible-inventory and
# ansible-playbook, which answer as runner_read.yml's and runner_restart.yml's plays would, and GitHub's Actions API,
# stubbed. No VM or GitHub is reached. A tenant root of the spec's own; nothing here is the live inventory.
RSpec.describe "GitHub runner jobs" do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:token) { "github_pat_#{'g' * 40}" }
  let(:api) { "https://api.github.com/repos/hostilecity/op-works/actions" }
  let(:now) { Time.zone.parse("2026-12-16 14:03:00 UTC") }
  let(:report) do
    { "service" => "actions.runner.hostilecity-op-works.runner.service",
      "unit" => "LoadState=loaded\nActiveState=active\nSubState=running\nActiveEnterTimestamp=@1796810400",
      "registered" => true, "worker_seconds" => 185,
      "job_lines" => [ "2026-12-16 13:00:01Z: Running job: build", "2026-12-16 13:06:00Z: Job build completed with result: Succeeded", "2026-12-16 14:00:01Z: Running job: deploy" ],
      "version" => "2.338.0", "work_bytes" => 24_000_000_000, "disk" => [ 25_000_000_000, 80_000_000_000 ], "disk_limit" => 80, "user" => "runner",
      "docker" => "LoadState=loaded\nActiveState=active", "docker_group" => true }
  end

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def lines(run) = run.log_lines.pluck(:text)

  def answer(messages, recap: "ok=12 changed=0 unreachable=0 failed=0")
    items = messages.map { "ok: [runner.example.net] => {\n    \"msg\": #{_1.to_json}\n}\n" }.join
    fake.join("out").write("#{items}PLAY RECAP ****\nrunner.example.net : #{recap}\n")
  end

  def workflow_run(id, status: "completed", attempt: 1) = { id:, run_attempt: attempt, run_number: id - 800, name: "Deploy", status:, event: "push", head_branch: "main", head_sha: "3e1f0c2" + ("a" * 33) }

  def github_job(id, run, runner: "runner", status: "completed", conclusion: "success", started: now - 1.hour)
    { id:, run_id: run, name: "deploy", workflow_name: "Deploy", status:, conclusion:, started_at: started.iso8601, completed_at: (started + 400).iso8601,
      html_url: "https://github.com/hostilecity/op-works/actions/runs/#{run}/job/#{id}", runner_name: runner, head_branch: "main", head_sha: "3e1f0c2" + ("a" * 33) }
  end

  def runs!(runs, page: 1)
    stub_request(:get, "#{api}/runs?created=%3E%3D2026-12-09&per_page=100&page=#{page}").with(headers: { "Authorization" => "Bearer #{token}" })
                                                                                      .to_return(status: 200, body: { total_count: runs.size, workflow_runs: runs }.to_json)
  end

  def jobs!(run, jobs, page: 1) = stub_request(:get, "#{api}/runs/#{run}/jobs?per_page=100&page=#{page}").to_return(status: 200, body: { jobs: }.to_json)

  def inputs!(inputs) = InstanceService.find_or_initialize_by(tenant: "runner", name: "runner")
                                       .update!(state: "generated", services: { "docker" => {}, "github_runner" => inputs }, commit_sha: "a" * 40, synced_at: now)

  before do
    travel_to(now)
    Tenant.new_tenant(name: "runner", posture: "public", vlan_id: 2801, subnet: "10.28.192.16/28", state: "ready", root_written: true).save!
    save("github", { repository: "hostilecity/op-works" }, token)
    save("vm_access", { user: "engineer" }, ssh_key)
    inputs!("repository" => "hostilecity/op-works", "labels" => %w[op-works-deploy deploy])
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { "runner.example.net" => { "instance_tenant" => "runner", "instance_name" => "runner" } } } }.to_json)
    record = %(ruby -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..] }.to_json) }' -- "$(basename "$0")" "$@")
    { "git" => <<~SH, "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => %(if [ "$ANSIBLE_DISPLAY_OK_HOSTS" = True ]; then cat "#{fake}/out"; else grep -v '"msg":' "#{fake}/out"; fi) }.each do |tool, body|
      case "$1" in
        clone) mkdir -p "$8/ansible" ;;
        rev-parse) echo "#{'a' * 40}" ;;
      esac
    SH
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    [ Runs::RunnerReadJob, Runs::RunnerRestartJob ].each do |job|
      stub_const("#{job}::WORKSPACES", -> { workspaces.join("runs") })
      stub_const("#{job}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    end
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  describe Runs::RunnerReadJob do
    def read
      run = Runs.read_runner!(tenant: "runner", name: "runner", actor: operator)
      described_class.perform_now(run.id)
      run.reload
    end

    it "reads the VM with runner_read.yml and the runner's jobs from GitHub, asking only about runs it hasn't read" do
      answer([ "OP_WORKS_RUNNER #{report.to_json}" ])
      runs!([ workflow_run(812, status: "in_progress"), workflow_run(811), workflow_run(810) ])
      jobs!(812, [ github_job(3, 812, status: "in_progress", conclusion: nil, started: now - 3.minutes) ])
      jobs!(811, [ github_job(2, 811), github_job(9, 811, runner: "GitHub Actions 12") ])
      jobs!(810, [ github_job(1, 810, conclusion: "failure", started: now - 1.day) ])
      run = read
      expect(run).to have_attributes(state: "succeeded", summary: "Busy: deploy. 2 jobs in the last 7 days.")
      expect(calls.last["args"]).to include("runner_read.yml", "--limit", "runner.example.net")
      expect(calls.last["args"]).not_to include("--check")
      read = RunnerRead.sole
      expect(read).to have_attributes(state: "busy", run:, jobs_note: nil)
      expect(read.vm).to include("service" => "actions.runner.hostilecity-op-works.runner.service", "registered" => true, "active_state" => "active",
                                 "active_since" => "2026-12-09T10:00:00Z", "worker_seconds" => 185, "job" => "deploy", "runner_name" => "runner",
                                 "repository" => "hostilecity/op-works", "labels" => %w[op-works-deploy deploy], "version" => "2.338.0", "user" => "runner",
                                 "work_bytes" => 24_000_000_000, "disk_used" => 25_000_000_000, "disk_size" => 80_000_000_000, "disk_limit" => 80, "docker" => "active")
      expect(read.jobs.map { _1.values_at("id", "run", "status", "conclusion") }).to eq([ [ 3, "812/1", "in_progress", nil ], [ 2, "811/1", "completed", "success" ], [ 1, "810/1", "completed", "failure" ] ])
      expect(read.scanned_runs).to contain_exactly("811/1", "810/1")
      expect(read.current_job).to include("name" => "deploy", "seconds" => 185, "github" => include("id" => 3, "url" => "https://github.com/hostilecity/op-works/actions/runs/812/job/3"))

      # The next read asks only about the run still in progress and a new one; one past the week is dropped.
      WebMock.reset!
      runs!([ workflow_run(813), workflow_run(812), workflow_run(811) ])
      done = [ jobs!(813, []), jobs!(812, [ github_job(3, 812, started: now - 3.minutes) ]) ]
      answer([ "OP_WORKS_RUNNER #{report.merge('worker_seconds' => nil).to_json}" ])
      expect(read.reload.state).to eq("busy")
      run = self.read
      expect(run.summary).to eq("Online. 2 jobs in the last 7 days.")
      done.each { expect(_1).to have_been_requested.once }
      expect(RunnerRead.sole.jobs.map { _1.values_at("id", "status") }).to eq([ [ 3, "completed" ], [ 2, "completed" ] ])
      expect(RunnerRead.sole.scanned_runs).to contain_exactly("811/1", "812/1", "813/1")
      expect(RunnerRead.sole.vm["job"]).to be_nil
    end

    it "reads a run again when it is attempted again, and goes on next time past what one read covers" do
      answer([ "OP_WORKS_RUNNER #{report.to_json}" ])
      RunnerRead.create!(tenant: "runner", name: "runner", state: "online", read_at: now - 5.minutes, scanned_runs: [ "811/1" ],
                         jobs: [ { "id" => 2, "run" => "811/1", "status" => "completed", "conclusion" => "failure", "started_at" => (now - 1.hour).iso8601 } ])
      runs!((1..100).map { workflow_run(900 + _1) })
      runs!([ workflow_run(811, attempt: 2) ], page: 2)
      (901..940).each { jobs!(_1, []) }
      read
      expect(RunnerRead.sole.jobs_note).to eq("GitHub has more runs than one read covers: the next read goes on.")
      expect(RunnerRead.sole.jobs.map { _1["id"] }).to eq([ 2 ]) # kept: its new attempt isn't read yet
      expect(RunnerRead.sole.scanned_runs.size).to eq(40)

      (941..1000).each { jobs!(_1, []) }
      jobs!(811, [ github_job(2, 811) ])
      read
      expect(RunnerRead.sole.scanned_runs.size).to eq(80)
      read
      expect(RunnerRead.sole.jobs.map { _1.values_at("id", "conclusion", "run") }).to eq([ [ 2, "success", "811/2" ] ])
      expect(RunnerRead.sole.jobs_note).to be_nil
      expect(RunnerRead.sole.scanned_runs.size).to eq(101)
    end

    it "follows a run's pages of jobs, and keeps a week's jobs of runs past the pages one read lists" do
      answer([ "OP_WORKS_RUNNER #{report.to_json}" ])
      runs!([ workflow_run(811) ])
      jobs!(811, (1..100).map { github_job(1000 + _1, 811, runner: "other") })
      jobs!(811, [ github_job(2, 811) ], page: 2)
      read
      expect(RunnerRead.sole.jobs.map { _1["id"] }).to eq([ 2 ])

      old = { "id" => 7, "run" => "700/1", "status" => "completed", "conclusion" => "success", "started_at" => (now - 6.days).iso8601 }
      gone = old.merge("id" => 8, "run" => "600/1", "started_at" => (now - 8.days).iso8601)
      RunnerRead.sole.update!(jobs: [ old, gone ], scanned_runs: [ "700/1", "600/1" ])
      (1..3).each { |page| runs!((1..100).map { workflow_run((page * 1000) + _1) }, page:) }
      stub_request(:get, %r{\A#{api}/runs/\d+/jobs}).to_return(status: 200, body: { jobs: [] }.to_json)
      read
      expect(RunnerRead.sole.jobs.map { _1["id"] }).to eq([ 7 ]) # not listed, but within the week
      expect(RunnerRead.sole.scanned_runs).to include("700/1", "600/1")
    end

    it "stops at three pages of runs, saying so" do
      answer([ "OP_WORKS_RUNNER #{report.to_json}" ])
      (1..3).each { |page| runs!((1..100).map { workflow_run((page * 1000) + _1) }, page:) }
      stub_request(:get, %r{\A#{api}/runs/\d+/jobs}).to_return(status: 200, body: { jobs: [] }.to_json)
      read
      expect(RunnerRead.sole.jobs_note).to eq("The week has more than 300 workflow runs: only the newest 300 are read. GitHub has more runs than one read covers: the next read goes on.")
      RunnerRead.sole.update!(scanned_runs: (1..3).flat_map { |page| (1..100).map { "#{(page * 1000) + _1}/1" } })
      read
      expect(RunnerRead.sole.jobs_note).to eq("The week has more than 300 workflow runs: only the newest 300 are read.")
    end

    it "keeps the jobs and says why when GitHub can't be read, the runner serves another repository or isn't registered" do
      answer([ "OP_WORKS_RUNNER #{report.to_json}" ])
      stub_request(:get, "#{api}/runs?created=%3E%3D2026-12-09&per_page=100&page=1").to_return(status: 403, body: { message: "Resource not accessible by personal access token" }.to_json)
      run = read
      expect(run.state).to eq("succeeded")
      expect(RunnerRead.sole.jobs_note).to eq("GitHub's jobs couldn't be read: GitHub wouldn't list the workflow runs (HTTP 403: Resource not accessible by personal access token)")
      expect(lines(run)).to include("GitHub's jobs couldn't be read: GitHub wouldn't list the workflow runs (HTTP 403: Resource not accessible by personal access token)")
      runs!([ workflow_run(811) ])
      stub_request(:get, "#{api}/runs/811/jobs?per_page=100&page=1").to_return(status: 404, body: { message: "Not Found" }.to_json)
      run = read
      expect(RunnerRead.sole.jobs_note).to eq("GitHub didn't answer for 1 of the runs; the next read tries them again.")
      expect(lines(run)).to include("GitHub: the jobs of workflow run 811: HTTP 404: Not Found")
      expect(RunnerRead.sole.scanned_runs).to be_empty
      stub_request(:get, "#{api}/runs/811/jobs?per_page=100&page=1").to_return(status: 200, body: "not json")
      expect(lines(read)).to include("GitHub: the jobs of workflow run 811: the answer (HTTP 200) wasn't JSON")

      inputs!("repository" => "hostilecity/other", "labels" => %w[x])
      read
      expect(RunnerRead.sole.jobs_note).to eq("Jobs are read for hostilecity/op-works only, the GitHub integration's repository; this runner serves hostilecity/other.")
      inputs!("repository" => "evil.com/x/y", "labels" => [ "X Y", "ok" ])
      read
      expect(RunnerRead.sole.jobs_note).to end_with("this runner serves another.")
      expect(RunnerRead.sole.vm.values_at("repository", "labels")).to eq([ nil, %w[ok] ])
      inputs!("repository" => "hostilecity/op-works", "labels" => %w[deploy])
      answer([ "OP_WORKS_RUNNER #{report.merge('registered' => false, 'unit' => 'LoadState=loaded\nActiveState=active').to_json}" ])
      run = read
      expect(RunnerRead.sole).to have_attributes(state: "offline", jobs_note: "The runner isn't registered, so it has no jobs.")
      expect(run.summary).to eq("Offline. 0 jobs in the last 7 days. The runner isn't registered, so it has no jobs.")
    end

    it "reads status as online, busy or offline, a job that has ended, and odd values as unknown" do
      runs!([])
      { report.merge("worker_seconds" => nil) => [ "online", nil ],
        report.merge("job_lines" => report["job_lines"] + [ "2026-12-16 14:05:00Z: Job deploy completed with result: Succeeded" ]) => [ "busy", nil ],
        report.merge("job_lines" => []) => [ "busy", nil ],
        report.merge("unit" => "LoadState=loaded\nActiveState=inactive\nSubState=dead") => [ "offline", "deploy" ],
        report.merge("service" => "") => [ "offline", "deploy" ] }.each do |reported, (state, job)|
        answer([ "OP_WORKS_RUNNER #{reported.to_json}" ])
        read
        expect(RunnerRead.sole.state).to eq(state)
        expect(RunnerRead.sole.vm["job"]).to eq(job)
      end
      answer([ "OP_WORKS_RUNNER #{report.merge('version' => 'not a version', 'work_bytes' => -1, 'disk' => [ 'x' ], 'disk_limit' => '80', 'worker_seconds' => 'x',
                                               'unit' => 'ActiveEnterTimestamp=', 'docker' => 'LoadState=not-found').to_json}" ])
      read
      expect(RunnerRead.sole.vm.values_at("version", "work_bytes", "disk_used", "disk_size", "disk_limit", "worker_seconds", "active_since", "docker", "job"))
        .to eq([ nil, nil, nil, nil, nil, nil, nil, "not_installed", nil ])
      answer([ "OP_WORKS_RUNNER #{report.merge('docker' => "LoadState=loaded\nActiveState=failed", 'registered' => 'yes', 'service' => 'sshd.service').to_json}" ])
      read
      expect(RunnerRead.sole.vm.values_at("docker", "registered", "runner_name", "service")).to eq([ "inactive", false, "runner", nil ])
      # RUNNER-DOCKER-OPTIONAL: Docker left on an instance whose services no longer include docker isn't the jobs'.
      [ false, "true", nil ].each do |group|
        answer([ "OP_WORKS_RUNNER #{report.merge('docker_group' => group).to_json}" ])
        read
        expect(RunnerRead.sole.vm["docker"]).to eq("not_for_jobs")
      end
      answer([ "OP_WORKS_RUNNER #{report.merge('docker' => 'LoadState=not-found', 'docker_group' => false).to_json}" ])
      read
      expect(RunnerRead.sole.vm["docker"]).to eq("not_installed")
    end

    it "records nothing for a read that was cancelled" do
      allow_any_instance_of(described_class).to receive(:playbook).and_raise(Runs::Ended)
      expect { read }.not_to change(RunnerRead, :count)
    end

    it "records an unreachable VM or a failed read, keeping what the read before found" do
      answer([ "OP_WORKS_RUNNER #{report.to_json}" ])
      runs!([])
      read
      answer([], recap: "ok=0 changed=0 unreachable=1 failed=0")
      run = read
      expect(lines(run).last).to eq("Failed: runner couldn't be reached.")
      expect(RunnerRead.sole).to have_attributes(state: "unreachable", run:)
      expect(RunnerRead.sole.vm["runner_name"]).to eq("runner")

      answer([], recap: "ok=3 changed=0 unreachable=0 failed=1")
      expect(lines(read).last).to eq("Failed: The runner read didn't finish: 1 failed.")
      expect(RunnerRead.sole.state).to eq("failed")
      fake.join("out").write("PLAY RECAP ****\n")
      expect(lines(read).last).to eq("Failed: The runner read didn't finish.")
      answer([])
      expect(lines(read).last).to eq("Failed: The play reported nothing.")
      [ "OP_WORKS_RUNNER not json", "OP_WORKS_RUNNER []", "OP_WORKS_RUNNER #{report.except('docker').to_json}", "OP_WORKS_RUNNER #{report.except('registered').to_json}" ].each do |bad|
        answer([ bad ])
        expect(lines(read).last).to eq("Failed: The play's report isn't the shape runner_read.yml prints.")
      end
      expect(RunnerRead.sole).to have_attributes(state: "failed")
      expect(RunnerRead.sole.vm["runner_name"]).to eq("runner")
    end
  end

  describe Runs::RunnerRestartJob do
    def restart
      run = Runs.restart_runner!(tenant: "runner", name: "runner", actor: operator)
      described_class.perform_now(run.id)
      run.reload
    end

    it "restarts with runner_restart.yml once no job runs, then reads the runner again" do
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: true, busy: false, active: 'active' }.to_json}" ])
      run = restart
      expect(run).to have_attributes(state: "succeeded", summary: "Restarted runner's runner: its service is active.")
      expect(calls.last["args"]).to include("runner_restart.yml", "--limit", "runner.example.net")
      expect(Run.order(:id).last).to have_attributes(job_type: "runner_read", started_by_type: "operator", started_by_id: operator.id)
      Run.where(job_type: "runner_read").update_all(state: "succeeded")
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: true, busy: false, active: 'failed' }.to_json}" ])
      expect(restart).to have_attributes(state: "failed", failure_reason: "check_failed",
                                         summary: "runner's runner was restarted, but its service is failed, not active: read its journal on the instance.")
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: true, busy: false, active: '' }.to_json}" ])
      expect(restart.summary).to start_with("runner's runner was restarted, but its service is in an unknown state")
    end

    it "fails with nothing restarted while a job still runs, or when the play doesn't finish or report, saying so" do
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: false, busy: true, active: 'active' }.to_json}" ])
      run = restart
      expect(run).to have_attributes(state: "failed", failure_reason: "refused",
                                     summary: "A job was still running after 30 minutes, so the runner wasn't restarted. Retry once it ends.")
      expect(Run.where(job_type: "runner_read")).to be_empty
      answer([], recap: "ok=1 changed=0 unreachable=1 failed=0")
      expect(restart).to have_attributes(failure_reason: "check_failed", summary: "The restart didn't finish: 1 unreachable, 0 failed: Retry.")
      fake.join("out").write("PLAY RECAP ****\n")
      expect(restart.summary).to eq("The restart didn't finish: Retry.")
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: false, busy: false, active: '', error: 'systemd has more than one runner service, so none was restarted.' }.to_json}" ])
      expect(restart).to have_attributes(failure_reason: "refused", summary: "systemd has more than one runner service, so none was restarted.")
      answer([])
      expect(lines(restart).last).to eq("Failed: The play reported nothing.")
      [ "OP_WORKS_RUNNER_RESTART {", "OP_WORKS_RUNNER_RESTART {}" ].each do |bad|
        answer([ bad ])
        expect(lines(restart).last).to eq("Failed: The play's report isn't the shape runner_restart.yml prints.")
      end
    end
  end

  describe RunnerReadsJob do
    def instance(name) = Instance.create!(tenant: "runner", name:, address: "module.#{name}", in_git: true, in_state: true)

    def services(name, services) = InstanceService.find_or_initialize_by(tenant: "runner", name:).update!(state: "generated", services:, commit_sha: "a" * 40, synced_at: now)

    it "reads each current VM with the runner on main, as the system, not twice, every 5 minutes in production" do
      instance("runner")
      instance("web")
      services("runner", "docker" => {}, "github_runner" => { "repository" => "hostilecity/op-works", "labels" => %w[deploy] })
      services("web", "docker" => {})
      services("gone", "github_runner" => {})
      Integration.for("vm_access").destroy!
      expect { RunnerReadsJob.perform_now }.not_to change(Run, :count)

      save("vm_access", { user: "engineer" }, ssh_key)
      expect { RunnerReadsJob.perform_now }.to change(Run, :count).by(1)
      expect(Run.last).to have_attributes(job_type: "runner_read", parameters: { "tenant" => "runner", "instance" => "runner" }, started_by_type: "system")
      expect { RunnerReadsJob.perform_now }.not_to change(Run, :count)
      schedule = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production").fetch("read_runners")
      expect(schedule).to eq("class" => "RunnerReadsJob", "schedule" => "every 5 minutes")
    end
  end
end

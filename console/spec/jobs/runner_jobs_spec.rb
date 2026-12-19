require "rails_helper"

# The GitHub runner's read and restart (SERVICE-TABS-RUNNER, RUNNER-REGISTRATION-SCOPE, FR-4.2) against stand-ins for
# git, ansible-inventory and ansible-playbook, which answer as runner_read.yml's and runner_restart.yml's plays would,
# and GitHub's API, stubbed: the GitHub App's installation tokens, and Actions. No VM or GitHub is reached. A tenant root
# of the spec's own, and generic example names; nothing here is the live inventory.
RSpec.describe "GitHub runner jobs" do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:token) { "github_pat_#{'g' * 40}" }
  let(:app_token) { "ghs_#{'a' * 36}" }
  let(:github) { "https://api.github.com" }
  let(:api) { "#{github}/repos/example-org/web-app/actions" }
  let(:now) { Time.zone.parse("2026-12-16 14:03:00 UTC") }
  let(:job_lines) { [ "2026-12-16 13:00:01Z: Running job: build", "2026-12-16 13:06:00Z: Job build completed with result: Succeeded", "2026-12-16 14:00:01Z: Running job: deploy" ] }
  let(:report) do
    { "runners" => [ runner("runner-1", worker: 185, lines: job_lines), runner("runner-2") ], "others" => [],
      "version" => "2.338.0", "work_bytes" => 24_000_000_000, "disk" => [ 25_000_000_000, 80_000_000_000 ], "disk_limit" => 80, "user" => "runner",
      "docker" => "LoadState=loaded\nActiveState=active", "docker_group" => true }
  end

  def runner(name, worker: nil, active: "active", registered: true, lines: [])
    { "name" => name, "service" => "actions.runner.#{name}.service", "unit" => "LoadState=loaded\nActiveState=#{active}\nSubState=running\nActiveEnterTimestamp=@1796810400\nMainPID=10",
      "registered" => registered, "worker_seconds" => worker, "job_lines" => lines }
  end

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def lines(run) = run.log_lines.pluck(:text)

  def answer(messages, recap: "ok=12 changed=0 unreachable=0 failed=0")
    items = messages.map { "ok: [runner.example.net] => {\n    \"msg\": #{_1.to_json}\n}\n" }.join
    fake.join("out").write("#{items}PLAY RECAP ****\nrunner.example.net : #{recap}\n")
  end

  def workflow_run(id, status: "completed", attempt: 1) = { id:, run_attempt: attempt, run_number: id - 800, name: "Deploy", status:, event: "push", head_branch: "main", head_sha: "3e1f0c2" + ("a" * 33) }

  def github_job(id, run, runner: "runner-1", status: "completed", conclusion: "success", started: now - 1.hour, repository: "example-org/web-app")
    { id:, run_id: run, name: "deploy", workflow_name: "Deploy", status:, conclusion:, started_at: started.iso8601, completed_at: (started + 400).iso8601,
      html_url: "https://github.com/#{repository}/actions/runs/#{run}/job/#{id}", runner_name: runner, head_branch: "main", head_sha: "3e1f0c2" + ("a" * 33) }
  end

  # The GitHub App's installation on the target, and a token narrowed to Actions and Metadata, read only.
  def app_token!(path: "/repos/example-org/web-app", repositories: [ "web-app" ])
    stub_request(:get, "#{github}#{path}/installation").to_return(status: 200, body: { id: 5001 }.to_json)
    body = { permissions: { actions: "read", metadata: "read" }, repositories: }.compact
    stub_request(:post, "#{github}/app/installations/5001/access_tokens").with(body: body.to_json).to_return(status: 201, body: { token: app_token }.to_json)
  end

  def runs!(runs, page: 1, api: self.api)
    stub_request(:get, "#{api}/runs?created=%3E%3D2026-12-09&per_page=100&page=#{page}").with(headers: { "Authorization" => "Bearer #{app_token}" })
                                                                                      .to_return(status: 200, body: { total_count: runs.size, workflow_runs: runs }.to_json)
  end

  def jobs!(run, jobs, page: 1, api: self.api) = stub_request(:get, "#{api}/runs/#{run}/jobs?per_page=100&page=#{page}").to_return(status: 200, body: { jobs: }.to_json)

  def inputs!(inputs) = InstanceService.find_or_initialize_by(tenant: "runner", name: "runner")
                                       .update!(state: "generated", services: { "docker" => {}, "github_runner" => inputs }, commit_sha: "a" * 40, synced_at: now)

  before do
    travel_to(now)
    Tenant.new_tenant(name: "runner", posture: "public", vlan_id: 2801, subnet: "10.28.192.16/28", state: "ready", root_written: true).save!
    save("github", { repository: "example-org/infra" }, token)
    save("vm_access", { user: "admin" }, ssh_key)
    github_app!(actor: operator)
    inputs!("target" => "repo:example-org/web-app", "runners" => 2, "labels" => %w[deploy ci], "user" => "runner")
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

    it "reads every runner with runner_read.yml and their jobs from GitHub with a narrowed token, asking only about runs it hasn't read" do
      app_token!
      answer([ "OP_WORKS_RUNNER #{report.to_json}" ])
      runs!([ workflow_run(812, status: "in_progress"), workflow_run(811), workflow_run(810) ])
      jobs!(812, [ github_job(3, 812, status: "in_progress", conclusion: nil, started: now - 3.minutes) ])
      jobs!(811, [ github_job(2, 811, runner: "runner-2"), github_job(9, 811, runner: "GitHub Actions 12"), github_job(10, 811, runner: "other-1") ])
      jobs!(810, [ github_job(1, 810, conclusion: "failure", started: now - 1.day) ])
      run = read
      expect(run).to have_attributes(state: "succeeded", summary: "Busy: 2 runners, 1 busy. 2 jobs in the last 7 days.")
      expect(calls.last["args"]).to include("runner_read.yml", "--limit", "runner.example.net")
      expect(calls.last["args"]).not_to include("--check")
      expect(lines(run).join("\n")).not_to include(app_token)
      read = RunnerRead.sole
      expect(read).to have_attributes(state: "busy", run:, jobs_note: nil)
      expect(read.vm).to include("target" => "repo:example-org/web-app", "count" => 2, "labels" => %w[deploy ci], "version" => "2.338.0", "user" => "runner",
                                 "work_bytes" => 24_000_000_000, "disk_used" => 25_000_000_000, "disk_size" => 80_000_000_000, "disk_limit" => 80, "docker" => "active", "others" => [])
      expect(read.vm["runners"]).to eq([
        { "name" => "runner-1", "service" => "actions.runner.runner-1.service", "registered" => true, "active_state" => "active", "sub_state" => "running",
          "active_since" => "2026-12-09T10:00:00Z", "worker_seconds" => 185, "job" => "deploy" },
        { "name" => "runner-2", "service" => "actions.runner.runner-2.service", "registered" => true, "active_state" => "active", "sub_state" => "running",
          "active_since" => "2026-12-09T10:00:00Z", "worker_seconds" => nil, "job" => nil }
      ])
      expect(read.jobs.map { _1.values_at("id", "run", "status", "conclusion", "runner", "repository") }).to eq([
        [ 3, "812/1", "in_progress", nil, "runner-1", "example-org/web-app" ], [ 2, "811/1", "completed", "success", "runner-2", "example-org/web-app" ],
        [ 1, "810/1", "completed", "failure", "runner-1", "example-org/web-app" ]
      ])
      expect(read.scanned_runs).to contain_exactly("811/1", "810/1")
      expect(read.runners.map { _1.values_at("name", "status") }).to eq([ %w[runner-1 busy], %w[runner-2 online] ])
      expect(read.runners.first["github"]).to include("id" => 3, "url" => "https://github.com/example-org/web-app/actions/runs/812/job/3")
      expect(read.target).to eq(RunnerTarget.parse("repo:example-org/web-app"))

      # The next read asks only about the run still in progress and a new one; one past the week is dropped.
      WebMock.reset!
      app_token!
      runs!([ workflow_run(813), workflow_run(812), workflow_run(811) ])
      done = [ jobs!(813, []), jobs!(812, [ github_job(3, 812, started: now - 3.minutes) ]) ]
      answer([ "OP_WORKS_RUNNER #{report.merge('runners' => [ runner('runner-1'), runner('runner-2') ]).to_json}" ])
      run = self.read
      expect(run.summary).to eq("Online: 2 runners, 0 busy. 2 jobs in the last 7 days.")
      done.each { expect(_1).to have_been_requested.once }
      expect(RunnerRead.sole.jobs.map { _1.values_at("id", "status") }).to eq([ [ 3, "completed" ], [ 2, "completed" ] ])
      expect(RunnerRead.sole.scanned_runs).to contain_exactly("811/1", "812/1", "813/1")
    end

    it "reads an organization's jobs across the repositories its installation sees, each with its repository, noting one it can't list" do
      inputs!("target" => "org:example-org", "runners" => 1, "labels" => %w[deploy], "user" => "runner")
      app_token!(path: "/orgs/example-org", repositories: nil)
      stub_request(:get, "#{github}/installation/repositories?per_page=100&page=1").with(headers: { "Authorization" => "Bearer #{app_token}" })
                                                                               .to_return(status: 200, body: { repositories: [ { full_name: "example-org/api" }, { full_name: "example-org/web-app" }, { full_name: "jane-doe/x" }, "bad" ] }.to_json)
      answer([ "OP_WORKS_RUNNER #{report.merge('runners' => [ runner('runner-1') ]).to_json}" ])
      runs!([ workflow_run(811) ])
      jobs!(811, [ github_job(2, 811) ])
      api_repo = "#{github}/repos/example-org/api/actions"
      stub_request(:get, "#{api_repo}/runs?created=%3E%3D2026-12-09&per_page=100&page=1").to_return(status: 403, body: { message: "Forbidden" }.to_json)
      run = read
      expect(RunnerRead.sole.jobs.map { _1.values_at("id", "repository") }).to eq([ [ 2, "example-org/web-app" ] ])
      expect(RunnerRead.sole.jobs_note).to eq("GitHub didn't answer for 1 of the runs; the next read tries them again.")
      expect(lines(run)).to include("GitHub: example-org/api's workflow runs: GitHub wouldn't list the workflow runs (HTTP 403: Forbidden)")

      stub_request(:get, "#{api_repo}/runs?created=%3E%3D2026-12-09&per_page=100&page=1").to_return(status: 200, body: { workflow_runs: [ workflow_run(901) ] }.to_json)
      jobs!(901, [ github_job(5, 901, repository: "example-org/api") ], api: api_repo)
      stub_const("Runs::RunnerReadJob::MAX_REPOSITORIES", 1)
      read
      expect(RunnerRead.sole.jobs.map { _1.values_at("id", "repository") }).to eq([ [ 2, "example-org/web-app" ], [ 5, "example-org/api" ] ])
      expect(RunnerRead.sole.jobs_note).to eq("Only 1 of the organization's repositories are read.")
    end

    it "reads a run again when it is attempted again, and goes on next time past what one read covers" do
      app_token!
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
      app_token!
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
      expect(RunnerRead.sole.jobs_note).to eq("A repository has more than 300 workflow runs this week: only the newest are read. GitHub has more runs than one read covers: the next read goes on.")
      RunnerRead.sole.update!(scanned_runs: (1..3).flat_map { |page| (1..100).map { "#{(page * 1000) + _1}/1" } })
      read
      expect(RunnerRead.sole.jobs_note).to eq("A repository has more than 300 workflow runs this week: only the newest are read.")
    end

    it "keeps the jobs and says why when GitHub can't be read, the GitHub integration isn't set up or no runner is registered" do
      app_token!
      answer([ "OP_WORKS_RUNNER #{report.to_json}" ])
      stub_request(:get, "#{api}/runs?created=%3E%3D2026-12-09&per_page=100&page=1").to_return(status: 403, body: { message: "Resource not accessible by integration" }.to_json)
      run = read
      expect(run.state).to eq("succeeded")
      expect(RunnerRead.sole.jobs_note).to eq("GitHub's jobs couldn't be read: GitHub wouldn't list the workflow runs (HTTP 403: Resource not accessible by integration)")
      expect(lines(run)).to include("GitHub's jobs couldn't be read: GitHub wouldn't list the workflow runs (HTTP 403: Resource not accessible by integration)")
      runs!([ workflow_run(811) ])
      stub_request(:get, "#{api}/runs/811/jobs?per_page=100&page=1").to_return(status: 404, body: { message: "Not Found" }.to_json)
      run = read
      expect(RunnerRead.sole.jobs_note).to eq("GitHub didn't answer for 1 of the runs; the next read tries them again.")
      expect(lines(run)).to include("GitHub: the jobs of workflow run 811: HTTP 404: Not Found")
      stub_request(:get, "#{api}/runs/811/jobs?per_page=100&page=1").to_return(status: 200, body: "not json")
      expect(lines(read)).to include("GitHub: the jobs of workflow run 811: the answer (HTTP 200) wasn't JSON")
      stub_request(:get, "#{github}/repos/example-org/web-app/installation").to_return(status: 404, body: { message: "Not Found" }.to_json)
      read
      expect(RunnerRead.sole.jobs_note).to eq("GitHub's jobs couldn't be read: GitHub wouldn't find the GitHub App's installation on example-org/web-app (HTTP 404: Not Found)")

      inputs!("target" => "evil.com/x", "runners" => 2, "labels" => [ "X Y", "ok" ])
      read
      expect(RunnerRead.sole.jobs_note).to eq("Set up the GitHub integration to read the runners' jobs.")
      expect(RunnerRead.sole.vm.values_at("target", "labels")).to eq([ nil, %w[ok] ])
      inputs!("target" => "repo:example-org/web-app", "runners" => 2, "labels" => %w[deploy])
      answer([ "OP_WORKS_RUNNER #{report.merge('runners' => [ runner('runner-1', registered: false) ]).to_json}" ])
      run = read
      expect(RunnerRead.sole).to have_attributes(state: "offline", jobs_note: "No runner is registered, so there are no jobs.")
      expect(run.summary).to eq("Offline: 1 runner, 0 busy. 0 jobs in the last 7 days. No runner is registered, so there are no jobs.")

      answer([ "OP_WORKS_RUNNER #{report.to_json}" ])
      Integration.for("github_app").destroy!
      read
      expect(RunnerRead.sole.jobs_note).to eq("Set up the GitHub integration to read the runners' jobs.")
      github_app!(actor: operator).update_columns(credential_box: Integration.for("github").credential_box) # sealed for another integration
      expect(read.state).to eq("succeeded") # a key this worker can't open: the instance is still read
      expect(RunnerRead.sole.jobs_note).to eq("Set up the GitHub integration to read the runners' jobs.")
    end

    it "reads each runner as online, busy or offline, a job that has ended, only the install's names, other units, and odd values as unknown" do
      app_token!
      runs!([])
      { runner("runner-1") => [ "online", nil ],
        runner("runner-1", worker: 185, lines: job_lines + [ "2026-12-16 14:05:00Z: Job deploy completed with result: Succeeded" ]) => [ "busy", nil ],
        runner("runner-1", worker: 185) => [ "busy", nil ],
        runner("runner-1", worker: 185, lines: job_lines, active: "inactive") => [ "offline", "deploy" ],
        runner("runner-1", worker: 185, lines: job_lines).merge("service" => "") => [ "offline", "deploy" ] }.each do |reported, (state, job)|
        answer([ "OP_WORKS_RUNNER #{report.merge('runners' => [ reported ]).to_json}" ])
        read
        expect(RunnerRead.sole.state).to eq(state)
        expect(RunnerRead.sole.vm["runners"].sole["job"]).to eq(job)
      end
      answer([ "OP_WORKS_RUNNER #{report.merge('runners' => [ runner('runner-1'), runner('runner-2', active: 'failed'), runner('other-1'), runner('runner-21'), 'x' ],
                                               'others' => [ 'actions.runner.example-org.lb.service', 'sshd.service' ]).to_json}" ])
      read
      expect(RunnerRead.sole).to have_attributes(state: "online")
      expect(RunnerRead.sole.runners.map { _1.values_at("name", "status") }).to eq([ %w[runner-1 online], %w[runner-2 offline] ])
      expect(RunnerRead.sole.vm["others"]).to eq([ "actions.runner.example-org.lb.service" ])
      answer([ "OP_WORKS_RUNNER #{report.merge('runners' => [], 'version' => 'not a version', 'work_bytes' => -1, 'disk' => [ 'x' ], 'disk_limit' => '80',
                                               'docker' => 'LoadState=not-found').to_json}" ])
      read
      expect(RunnerRead.sole).to have_attributes(state: "offline")
      expect(RunnerRead.sole.vm.values_at("version", "work_bytes", "disk_used", "disk_size", "disk_limit", "docker")).to eq([ nil, nil, nil, nil, nil, "not_installed" ])
      odd = runner("runner-1", worker: "x").merge("unit" => "ActiveEnterTimestamp=", "registered" => "yes", "service" => "sshd.service")
      answer([ "OP_WORKS_RUNNER #{report.merge('runners' => [ odd ], 'docker' => "LoadState=loaded\nActiveState=failed").to_json}" ])
      read
      expect(RunnerRead.sole.vm["runners"].sole.values_at("worker_seconds", "active_since", "registered", "service")).to eq([ nil, nil, false, nil ])
      expect(RunnerRead.sole.vm["docker"]).to eq("inactive")
      # RUNNER-DOCKER-OPTIONAL: Docker left on an instance whose services no longer include docker isn't the jobs'.
      [ false, "true", nil ].each do |group|
        answer([ "OP_WORKS_RUNNER #{report.merge('docker_group' => group).to_json}" ])
        read
        expect(RunnerRead.sole.vm["docker"]).to eq("not_for_jobs")
      end
    end

    it "records nothing for a read that was cancelled" do
      allow_any_instance_of(described_class).to receive(:playbook).and_raise(Runs::Ended)
      expect { read }.not_to change(RunnerRead, :count)
    end

    it "records an unreachable VM or a failed read, keeping what the read before found" do
      app_token!
      answer([ "OP_WORKS_RUNNER #{report.to_json}" ])
      runs!([])
      read
      answer([], recap: "ok=0 changed=0 unreachable=1 failed=0")
      run = read
      expect(lines(run).last).to eq("Failed: runner couldn't be reached.")
      expect(RunnerRead.sole).to have_attributes(state: "unreachable", run:)
      expect(RunnerRead.sole.vm["runners"].size).to eq(2)

      answer([], recap: "ok=3 changed=0 unreachable=0 failed=1")
      expect(lines(read).last).to eq("Failed: The runner read didn't finish: 1 failed.")
      expect(RunnerRead.sole.state).to eq("failed")
      fake.join("out").write("PLAY RECAP ****\n")
      expect(lines(read).last).to eq("Failed: The runner read didn't finish.")
      answer([])
      expect(lines(read).last).to eq("Failed: The play reported nothing.")
      [ "OP_WORKS_RUNNER not json", "OP_WORKS_RUNNER []", "OP_WORKS_RUNNER #{report.except('docker').to_json}", "OP_WORKS_RUNNER #{report.except('runners').to_json}" ].each do |bad|
        answer([ bad ])
        expect(lines(read).last).to eq("Failed: The play's report isn't the shape runner_read.yml prints.")
      end
      expect(RunnerRead.sole).to have_attributes(state: "failed")
      expect(RunnerRead.sole.vm["runners"].size).to eq(2)
    end
  end

  describe Runs::RunnerRestartJob do
    def restart
      run = Runs.restart_runner!(tenant: "runner", name: "runner", actor: operator)
      described_class.perform_now(run.id)
      run.reload
    end

    it "restarts every runner with runner_restart.yml, each after its job, then reads the runners again" do
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: %w[runner-1 runner-2], busy: [], active: { 'runner-1' => 'active', 'runner-2' => 'active' } }.to_json}" ])
      run = restart
      expect(run).to have_attributes(state: "succeeded", summary: "Restarted runner-1 and runner-2: their services are active.")
      expect(calls.last["args"]).to include("runner_restart.yml", "--limit", "runner.example.net")
      expect(Run.order(:id).last).to have_attributes(job_type: "runner_read", started_by_type: "operator", started_by_id: operator.id)
      Run.where(job_type: "runner_read").update_all(state: "succeeded")
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: %w[runner-1], busy: [], active: { 'runner-1' => 'active' } }.to_json}" ])
      expect(restart.summary).to eq("Restarted runner-1: its service is active.")
      Run.where(job_type: "runner_read").update_all(state: "succeeded")
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: %w[runner-1 runner-2], busy: [], active: { 'runner-1' => 'active', 'runner-2' => 'failed' } }.to_json}" ])
      expect(restart).to have_attributes(state: "failed", failure_reason: "check_failed",
                                         summary: "Restarted, but runner-2's service is failed, not active: read its journal on the instance.")
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: %w[runner-1], busy: [], active: { 'runner-1' => '' } }.to_json}" ])
      expect(restart.summary).to start_with("Restarted, but runner-1's service is in an unknown state")
    end

    it "fails while a runner's job still runs, the others restarted, or when the play doesn't finish or report, saying so" do
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: %w[runner-2], busy: %w[runner-1], active: { 'runner-1' => 'active', 'runner-2' => 'active' } }.to_json}" ])
      run = restart
      expect(run).to have_attributes(state: "failed", failure_reason: "refused",
                                     summary: "runner-1 still ran a job after 30 minutes, so it wasn't restarted; runner-2 was. Retry once its job ends.")
      expect(Run.where(job_type: "runner_read")).to be_empty
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: [], busy: %w[runner-1 runner-2], active: {} }.to_json}" ])
      expect(restart.summary).to eq("runner-1 and runner-2 still ran a job after 30 minutes, so they weren't restarted. Retry once their jobs end.")
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: %w[runner-1 runner-2], busy: %w[runner-3], active: {} }.to_json}" ])
      expect(restart.summary).to eq("runner-3 still ran a job after 30 minutes, so it wasn't restarted; runner-1 and runner-2 were. Retry once its job ends.")
      answer([], recap: "ok=1 changed=0 unreachable=1 failed=0")
      expect(restart).to have_attributes(failure_reason: "check_failed", summary: "The restart didn't finish: 1 unreachable, 0 failed: Retry.")
      fake.join("out").write("PLAY RECAP ****\n")
      expect(restart.summary).to eq("The restart didn't finish: Retry.")
      answer([ "OP_WORKS_RUNNER_RESTART #{{ restarted: [], busy: [], active: {}, error: 'systemd has no runner service, so none was restarted.' }.to_json}" ])
      expect(restart).to have_attributes(failure_reason: "refused", summary: "systemd has no runner service, so none was restarted.")
      answer([])
      expect(lines(restart).last).to eq("Failed: The play reported nothing.")
      [ "OP_WORKS_RUNNER_RESTART {", "OP_WORKS_RUNNER_RESTART {}", "OP_WORKS_RUNNER_RESTART #{{ restarted: true }.to_json}" ].each do |bad|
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
      services("runner", "docker" => {}, "github_runner" => { "target" => "org:example-org", "runners" => 1, "labels" => %w[deploy] })
      services("web", "docker" => {})
      services("gone", "github_runner" => {})
      Integration.for("vm_access").destroy!
      expect { RunnerReadsJob.perform_now }.not_to change(Run, :count)

      save("vm_access", { user: "admin" }, ssh_key)
      expect { RunnerReadsJob.perform_now }.to change(Run, :count).by(1)
      expect(Run.last).to have_attributes(job_type: "runner_read", parameters: { "tenant" => "runner", "instance" => "runner" }, started_by_type: "system")
      expect { RunnerReadsJob.perform_now }.not_to change(Run, :count)
      schedule = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production").fetch("read_runners")
      expect(schedule).to eq("class" => "RunnerReadsJob", "schedule" => "every 5 minutes")
    end
  end
end

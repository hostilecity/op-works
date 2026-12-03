require "rails_helper"

# How the worker runs a run (P1-RUNS, FR-S.1, NFR-2), and acceptance part 2: a worker restart ends a running run as
# failed with the reason interrupted, and secret values are masked in logs. The tool is git (installed everywhere and in
# Runs::Command::TOOLS), standing in for Terraform.
RSpec.describe RunJob do
  let(:operator) { create(:operator) }
  let(:secret) { "s3cr3t-vsphere-p@ss" }
  let(:run) { Run.create!(job_type: "plan", parameters: { "project" => "fleet" }, project: "fleet", secret_names: [ "vsphere_password" ], **Run.starter_columns(operator)) }
  let(:workspace) { Dir.mktmpdir }

  after { FileUtils.remove_entry(workspace) }

  def lines = run.log_lines.pluck(:text)

  # What a job type's execute does, for this example.
  def executes(&block)
    allow_any_instance_of(Runs::PlanJob).to receive(:secrets_for).and_return("vsphere_password" => secret)
    allow_any_instance_of(Runs::PlanJob).to receive(:execute) { |job, run, log| block.call(job.send(:command, log, timeout: 5.seconds), run, log) }
  end

  it "claims the run, logs the command and its output, and ends it succeeded, recording start and end" do
    executes { |command| command.run(%w[git --version], chdir: workspace) }
    Runs::PlanJob.perform_now(run.id)

    expect(run.reload).to have_attributes(state: "succeeded", started_at: be_present, finished_at: be_present, worker: match(/:\d+\z/), failure_reason: nil)
    expect(lines).to eq([ "$ git --version", lines[1], "Finished." ])
    expect(lines[1]).to start_with("git version")
    expect(run.log_lines.pluck(:stream)).to eq(%w[console out console])
    expect(AuditEvent.where(target_type: "Run").order(:id).pluck(:action, :changeset)).to eq([
      [ "run.started", { "job_type" => "plan", "worker" => run.worker } ],
      [ "run.finished", { "state" => %w[running succeeded] } ]
    ])
  end

  it "masks every secret value it injects, in the command line and the output, and never stores it (acceptance)" do
    executes do |command|
      command.run([ "git", "-c", "user.name=#{secret}", "config", "--get", "user.name" ], chdir: workspace)
      command.run([ "git", "-c", "user.name=before-#{secret}-after", "config", "--get", "user.name" ], chdir: workspace)
    end
    Runs::PlanJob.perform_now(run.id)

    expect(lines).to include("$ git -c user.name=[vsphere_password] config --get user.name", "[vsphere_password]", "before-[vsphere_password]-after")
    expect(RunLogLine.where("text LIKE ?", "%#{secret}%")).to be_empty
    expect(AuditEvent.all.map { |e| e.attributes.to_json }.join).not_to include(secret)
  end

  it "masks a multi-line secret line by line, the longest first, and leaves values too short to mask" do
    masker = RunLog::Masker.new("key" => "-----BEGIN KEY-----\nAAAABBBB\n-----END KEY-----", "short" => "abc", "outer" => "AAAABBBBCC")
    expect(masker.call("x AAAABBBBCC -----BEGIN KEY----- AAAABBBB abc")).to eq("x [outer] [key] [key] abc")
  end

  it "runs the tool with an empty environment, without a shell, from the run's workspace" do
    ENV["CONSOLE_LEAK_CHECK"] = "leaked"
    executes { |command| command.run([ "git", "-c", "alias.env=!env", "env" ], env: { "TF_VAR_example" => "given" }, chdir: workspace) }
    Runs::PlanJob.perform_now(run.id)
    env = lines.grep(/\A[A-Za-z_]+=/).to_h { _1.split("=", 2) }
    expect(env).to include("TF_VAR_example" => "given", "HOME" => workspace, "LANG" => "C.UTF-8")
    expect(env).not_to have_key("CONSOLE_LEAK_CHECK")
    expect(env.keys).not_to include("DATABASE_URL", "SECRET_KEY_BASE", "SECOND_FACTOR_KEY", "RAILS_ENV")
  ensure
    ENV.delete("CONSOLE_LEAK_CHECK")
  end

  it "refuses a command that is a string, empty, or not a worker tool" do
    command = Runs::Command.new(RunLog.new(run))
    [ "git --version", [], [ "bash", "-c", "id" ], [ "/usr/bin/git" ], [ :git ] ].each do |argv|
      expect { command.run(argv, chdir: workspace) }.to raise_error(ArgumentError), argv.inspect
    end
  end

  it "ends the run failed with exit_status when a command fails, and logs why" do
    executes { |command| command.run(%w[git no-such-command], chdir: workspace) }
    Runs::PlanJob.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "exit_status")
    expect(lines.last(2)).to eq([ "Exited with status 1.", "Failed: git exited with status 1" ])
    expect(AuditEvent.where(action: "run.finished").sole.changeset).to eq("state" => %w[running failed], "reason" => "exit_status")
  end

  it "stops a command that runs past its timeout, even when it prints nothing" do
    executes { |command| command.run([ "git", "-c", "alias.wait=!sleep 30", "wait" ], chdir: workspace) }
    allow_any_instance_of(Runs::PlanJob).to receive(:command) { |_job, log, **| Runs::Command.new(log, timeout: 0.5.seconds) }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Runs::PlanJob.perform_now(run.id)
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 15
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(lines.last).to eq("Failed: git ran longer than 0.5 seconds and was stopped")
  end

  it "ends the run failed with error on an unexpected exception, logging only its class (a message can carry a value)" do
    executes { |*| raise ArgumentError, "connection failed: password=#{secret}" }
    expect { Runs::PlanJob.perform_now(run.id) }.not_to raise_error # discarded: a run is never retried by the queue
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(lines).to eq([ "Failed: ArgumentError" ])
  end

  it "runs a run once: a second worker, or a cancelled run, does nothing" do
    executes { |command| command.run(%w[git --version], chdir: workspace) }
    Runs::PlanJob.perform_now(run.id)
    expect { Runs::PlanJob.perform_now(run.id) }.not_to(change { run.reload.log_lines.count })
    cancelled = Run.create!(job_type: "plan", parameters: { "project" => "fleet" }, state: "cancelled", **Run.starter_columns(operator))
    Runs::PlanJob.perform_now(cancelled.id)
    expect(cancelled.reload.log_lines).to be_empty
  end

  it "beats while a run is running, and stops when it ends" do
    stub_const("Runs::HEARTBEAT_EVERY", 0.05.seconds)
    beats = []
    allow_any_instance_of(Run).to receive(:beat!).and_wrap_original { |original, *args| beats << Time.current; original.call(*args) }
    executes { |command| command.run([ "git", "-c", "alias.wait=!sleep 0.4", "wait" ], chdir: workspace) }
    Runs::PlanJob.perform_now(run.id)
    count = beats.size
    expect(count).to be >= 3
    sleep 0.2
    expect(beats.size).to eq(count) # the heartbeat thread ended with the run
  end

  it "keeps a heartbeat while running" do
    run.update_columns(state: "running", heartbeat_at: 1.hour.ago)
    run.beat!(now: Time.current)
    expect(run.reload.heartbeat_at).to be_within(1.second).of(Time.current)
    run.update_columns(state: "succeeded")
    expect { run.beat! }.not_to(change { run.reload.heartbeat_at })
  end

  it "tells open pages: the log line by line and the header on each change of state" do
    executes { |command| command.run(%w[git --version], chdir: workspace) }
    expect { Runs::PlanJob.perform_now(run.id) }
      .to have_broadcasted_to(Turbo::StreamsChannel.send(:stream_name_from, [ run, :log ])).exactly(3).times
      .and have_broadcasted_to(Turbo::StreamsChannel.send(:stream_name_from, [ run, :state ])).twice
  end

  describe "a worker restart (NFR-2, acceptance)" do
    let(:now) { Time.current }

    before { run.update_columns(state: "running", started_at: now - 10.minutes, heartbeat_at: now - 5.minutes, worker: "old:1") }

    it "ends a running run whose heartbeat stopped as failed with the reason interrupted, with the system as actor" do
      expect(Runs.recover_interrupted!(now:)).to eq(1)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "interrupted", finished_at: be_within(1.second).of(now))
      expect(lines.sole).to start_with("Interrupted: the worker stopped while this run was running")
      expect(AuditEvent.where(action: "run.finished").sole).to have_attributes(actor_type: "system", changeset: { "state" => %w[running failed], "reason" => "interrupted" })
    end

    it "leaves a run another worker is still running alone, and finished or queued runs too" do
      run.update_columns(heartbeat_at: now - 20.seconds)
      queued = Run.create!(job_type: "plan", parameters: { "project" => "fleet" }, **Run.starter_columns(operator))
      expect(Runs.recover_interrupted!(now:)).to eq(0)
      expect([ run.reload.state, queued.reload.state ]).to eq(%w[running queued])
    end

    it "ends a running run that never sent a heartbeat" do
      run.update_columns(heartbeat_at: nil)
      expect(Runs.recover_interrupted!(now:)).to eq(1)
    end

    it "runs when the worker starts, and every minute" do
      expect(Runs).to receive(:recover_interrupted!).and_call_original
      SolidQueue::Supervisor.lifecycle_hooks[:start].each(&:call)
      expect(run.reload.failure_reason).to eq("interrupted")

      recurring = YAML.load_file(Rails.root.join("config/recurring.yml")).dig("production", "recover_interrupted_runs")
      expect(recurring).to eq("class" => "RecoverInterruptedRunsJob", "schedule" => "every minute")
      expect(Runs).to receive(:recover_interrupted!)
      RecoverInterruptedRunsJob.perform_now
    end
  end
end

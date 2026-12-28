require "rails_helper"

# How the worker runs a run (P1-RUNS, FR-S.1, NFR-2), and acceptance part 2: a worker restart ends a running run as
# failed with the reason interrupted, and secret values are masked in logs. The tool is git (installed everywhere and in
# Runs::Command::TOOLS), standing in for Terraform.
RSpec.describe RunJob do
  let(:operator) { create(:operator) }
  let(:secret) { "s3cr3t-vsphere-p@ss" }
  let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", secret_names: [ "vsphere_password" ], **Run.starter_columns(operator)) }
  let(:workspace) { Dir.mktmpdir }

  after { FileUtils.remove_entry(workspace) }

  def lines = run.log_lines.pluck(:text)

  # sleep, sh and env stand in for long-running tools and tools that start children; the real list stays as it is.
  def with_test_tools = stub_const("Runs::Command::TOOLS", Runs::Command::TOOLS + %w[sleep sh env])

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
      command.run([ "git", "rev-parse", "--sq-quote", secret ], chdir: workspace)
      command.run([ "git", "rev-parse", "--sq-quote", "before-#{secret}-after" ], chdir: workspace)
    end
    Runs::PlanJob.perform_now(run.id)

    expect(lines).to include("$ git rev-parse --sq-quote [vsphere_password]", " '[vsphere_password]'", " 'before-[vsphere_password]-after'")
    expect(RunLogLine.where("text LIKE ?", "%#{secret}%")).to be_empty
    expect(AuditEvent.all.map { |e| e.attributes.to_json }.join).not_to include(secret)
  end

  describe RunLog::Masker do
    it "masks a multi-line secret line by line, and a secret inside a longer one with both names" do
      masker = described_class.new("key" => "-----BEGIN KEY-----\nAAAABBBB\n-----END KEY-----", "outer" => "AAAABBBBCC")
      expect(masker.call("x AAAABBBBCC -----BEGIN KEY----- AAAABBBB")).to eq("x [key+outer] [key] [key]")
    end

    it "masks a value as other tools put it in JSON: < > & as they are, and nothing but ASCII, as Ansible does" do
      value = "pä<ss>&\"w\u{1F511}rd"
      masker = RunLog::Masker.new("PASSWORD" => value)
      plain, ascii, rails = 'pä<ss>&\"w🔑rd', 'p\u00e4<ss>&\"w\ud83d\udd11rd', 'pä\u003css\u003e\u0026\"w🔑rd'
      expect([ JSON.generate(value), value.to_json ]).to eq([ %("#{plain}"), %("#{rails}") ])
      [ plain, ascii, rails ].each { |form| expect(masker.call(%({"msg": "#{form}"}))).to eq('{"msg": "[PASSWORD]"}') }
    end

    it "masks the forms tools print a value in: URL-encoded, base64 (both alphabets) and JSON-escaped (review R71-5)" do
      value = "p@ss w/rd\"?>~"
      masker = described_class.new("pw" => value)
      [ CGI.escape(value), ERB::Util.url_encode(value), Base64.strict_encode64(value), Base64.urlsafe_encode64(value, padding: false), value.to_json[1...-1] ].each do |form|
        expect(masker.call("a=#{form};")).to eq("a=[pw];"), form
      end
    end

    it "masks overlapping matches of two secrets together, leaving no piece of either" do
      masker = described_class.new("left" => "abcdef123", "right" => "123xyz789")
      expect(masker.call("<abcdef123xyz789>")).to eq("<[left+right]>")
      expect(masker.call("aaaaaaa")).to eq("aaaaaaa")
      expect(described_class.new("rep" => "aaaaaa").call("aaaaaaaa!")).to eq("[rep]!")
    end

    it "refuses a value too short to mask, rather than leak it or hide ordinary words" do
      expect { described_class.new("pin" => "12345") }.to raise_error(ArgumentError, /pin is shorter than 6/)
      expect(described_class.new({}).call("as is")).to eq("as is")
    end
  end

  it "runs the tool with an empty environment, without a shell, from the run's workspace" do
    ENV["CONSOLE_LEAK_CHECK"] = "leaked"
    with_test_tools
    executes { |command| command.run(%w[env], env: { "TF_VAR_example" => "given" }, chdir: workspace) }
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

  it "refuses git options that set configuration or run another program, and an environment that isn't strings (review R71-15)" do
    command = Runs::Command.new(RunLog.new(run))
    [ %w[git -c alias.x=!id x], %w[git -calias.x=!id x], %w[git --config-env=core.pager=X log], %w[git -C /etc status],
      %w[git --exec-path=/tmp status], %w[git fetch --upload-pack=id origin], %w[git push --receive-pack=id], %w[git fetch -u id] ].each do |argv|
      expect { command.run(argv, chdir: workspace) }.to raise_error(ArgumentError, /git options/), argv.inspect
    end
    expect { command.run(%w[git status], env: { "A" => 1 }, chdir: workspace) }.to raise_error(ArgumentError, /environment/)
    expect(run.log_lines).to be_empty
  end

  it "ends the run failed with exit_status when a command fails, and logs why" do
    executes { |command| command.run(%w[git no-such-command], chdir: workspace) }
    Runs::PlanJob.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "exit_status")
    expect(run.exit_status).to eq(1)
    expect(lines.last(2)).to eq([ "Exited with status 1.", "Failed: git exited with status 1" ])
    expect(AuditEvent.where(action: "run.finished").sole.changeset).to include("state" => %w[running failed], "reason" => "exit_status")
  end

  it "lets a job accept a failing command when it asks to" do
    executes { |command, _run, log| log.out("status #{command.run(%w[git no-such-command], chdir: workspace, allow_failure: true)}") }
    Runs::PlanJob.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
    expect(lines).to include("status 1")
  end

  it "stops a command that runs past its timeout, even when it prints nothing" do
    with_test_tools
    executes { |command| command.run(%w[sleep 30], chdir: workspace) }
    allow_any_instance_of(Runs::PlanJob).to receive(:command) { |_job, log, **| Runs::Command.new(log, timeout: 0.5.seconds) }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Runs::PlanJob.perform_now(run.id)
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 10
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(lines.last).to eq("Failed: sleep ran longer than 0.5 seconds and was stopped")
  end

  it "ends what the tool started too: a background child neither holds the run open nor outlives it (review R71-4)" do
    with_test_tools
    executes { |command, _run, log| command.run([ "sh", "-c", "sleep 60 & echo child $!" ], chdir: workspace) }
    stub_const("Runs::Command::GRACE", 0.5)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Runs::PlanJob.perform_now(run.id)
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 10
    expect(run.reload.state).to eq("succeeded")
    child = lines.grep(/\Achild \d+\z/).sole.split.last.to_i
    # Gone, or a zombie waiting for this container's init to reap it: either way, no longer running.
    state = File.read("/proc/#{child}/stat").split[2] rescue "gone"
    expect(state).to eq("Z").or eq("gone")
  end

  it "stops waiting for a child that ignores TERM and holds the output, then kills it" do
    with_test_tools
    executes { |command| command.run([ "sh", "-c", "trap '' TERM; sleep 60 & echo started" ], chdir: workspace) }
    stub_const("Runs::Command::GRACE", 0.3)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Runs::PlanJob.perform_now(run.id)
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 10
    expect(run.reload.state).to eq("succeeded")
    expect(lines).to include("started")
  end

  it "lets a stopping worker's run go on, interrupting its tools only near the shutdown timeout (P1-DEPLOY, R71-4)" do
    with_test_tools
    stub_const("Runs::Command::STOP_MARGIN", 0.1)
    allow(SolidQueue).to receive(:shutdown_timeout).and_return(0.7)
    executes { |command| command.run(%w[sleep 30], chdir: workspace) }
    stopped_at = nil
    stopper = Thread.new do
      sleep 0.05 until Runs::Command.instance_variable_get(:@running).any?
      stopped_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      SolidQueue::Worker.lifecycle_hooks[:stop].each(&:call) # registered by config/initializers/solid_queue.rb
    end
    Runs::PlanJob.perform_now(run.id)
    stopper.join
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - stopped_at).to be >= 0.5 # not interrupted at once
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "interrupted")
    expect(lines.last).to eq("Failed: the worker stopped sleep")
  end

  it "doesn't interrupt a run that finishes before the shutdown timeout" do
    with_test_tools
    executes { |command| command.run(%w[sleep 0.3], chdir: workspace) }
    waiter = nil
    stopper = Thread.new do
      sleep 0.02 until Runs::Command.instance_variable_get(:@running).any?
      waiter = Runs::Command.interrupt_before(60) # what the stop hook starts, with a minute to go
    end
    Runs::PlanJob.perform_now(run.id)
    stopper.join
    expect(run.reload.state).to eq("succeeded")
    expect(waiter).to be_alive # still waiting: nothing was interrupted
  ensure
    waiter&.kill # so it can't interrupt a later example's tool (review R74-10)
  end

  it "keeps half a short shutdown timeout for the run before interrupting" do
    allow(Runs::Command).to receive(:interrupt_all)
    expect(Runs::Command).to receive(:sleep).with(30.0)
    Runs::Command.interrupt_before(60).join
    expect(Runs::Command).to have_received(:interrupt_all)
  end

  it "waits while a deploy has paused runs, staying queued and trying again (P1-DEPLOY)" do
    DeployPause.pause!(revision: "abc1234")
    executes { |*| raise "must not run" }
    expect { Runs::PlanJob.perform_now(run.id) }.to have_enqueued_job(Runs::PlanJob).with(run.id).at(a_value_within(1.second).of(RunJob::PAUSED_RETRY.from_now))
    expect(run.reload.state).to eq("queued")
    DeployPause.resume!
    executes { |command| command.run(%w[git --version], chdir: workspace) }
    Runs::PlanJob.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
  end

  # An apply waiting for CI (review of #253): parked, its job enqueued again, on no worker thread meanwhile.
  describe "a parked run" do
    it "parks, still running, its heartbeat when its job is due back, and goes on from execute when it's back" do
      looks = 0
      executes do |*|
        looks += 1
        raise Runs::Parked, 30.seconds if looks == 1
      end
      expect { Runs::PlanJob.perform_now(run.id) }.to have_enqueued_job(Runs::PlanJob).with(run.id).at(a_value_within(1.second).of(30.seconds.from_now))
      expect(run.reload).to have_attributes(state: "running", parked?: true, heartbeat_at: run.parked_until)
      expect(Runs.recover_interrupted!(now: run.parked_until + 30.seconds)).to eq(0) # not stale while it is due back
      travel_to(run.parked_until) { Runs::PlanJob.perform_now(run.id) }
      expect(run.reload).to have_attributes(state: "succeeded", parked_until: nil)
      expect(looks).to eq(2)
    end

    it "is ended as interrupted when its job never comes back and there's no queue to hold it" do
      run.update_columns(state: "running", queued_job_id: SecureRandom.uuid, parked_until: 1.minute.ago, heartbeat_at: 1.minute.ago - Runs::STALE_AFTER)
      expect(Runs.recover_interrupted!).to eq(1)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "interrupted", parked_until: nil)
    end

    it "is kept while the queue holds its job past its time, and ended as interrupted when the queue has none" do
      run.update_columns(state: "running", queued_job_id: SecureRandom.uuid, parked_until: 10.minutes.ago, heartbeat_at: 10.minutes.ago)
      solid_queue_job(run) # due ten minutes ago, still blocked behind its concurrency key
      expect(Runs.recover_interrupted!).to eq(0)
      expect(Runs.recover_interrupted!(now: 2.hours.from_now)).to eq(0) # the worker down for two hours: its job waits in the queue
      expect(run.reload).to have_attributes(state: "running", parked?: true)
      executes { |*| nil }
      Runs::PlanJob.perform_now(run.id) # the job, dispatched at last, goes on
      expect(run.reload).to have_attributes(state: "succeeded", parked_until: nil)

      run.update_columns(state: "running", failure_reason: nil, finished_at: nil, parked_until: 10.minutes.ago, heartbeat_at: 10.minutes.ago)
      SolidQueue::Job.update_all(finished_at: Time.current) # finished: nothing will bring it back
      expect(Runs.recover_interrupted!).to eq(1)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "interrupted", parked_until: nil)
      expect(lines.last).to start_with("Interrupted: its job was lost while it waited, parked until ")
    end

    it "does nothing when its run was ended while it was parked" do
      run.update_columns(state: "cancelled", parked_until: nil)
      executes { |*| raise "must not run" }
      Runs::PlanJob.perform_now(run.id)
      expect(run.reload.state).to eq("cancelled")
      run.update_columns(state: "running", parked_until: 1.second.from_now)
      Run.where(id: run.id).update_all(parked_until: nil) # unparked elsewhere since this was read
      expect(run.unpark!(worker: "w")).to be(false)
      expect(run.park!(1.second)).to be(true)
      run.update_columns(state: "failed", failure_reason: "error")
      expect(run.park!(1.second)).to be(false)
    end
  end

  it "stops the tool quietly when the run was ended elsewhere, and leaves the run as it was ended" do
    with_test_tools
    stub_const("Runs::HEARTBEAT_EVERY", 0.1.seconds)
    executes do |command, run|
      run.class.where(id: run.id).update_all(state: "failed", failure_reason: "interrupted", finished_at: Time.current)
      command.run(%w[sleep 30], chdir: workspace)
    end
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Runs::PlanJob.perform_now(run.id)
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 10
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "interrupted")
    expect(lines).to eq([ "$ sleep 30" ])
    expect(AuditEvent.where(action: "run.finished")).to be_empty
  end

  it "writes the log and beats from the job's own thread only, on one database connection (review R71-1)" do
    threads = []
    stub_const("Runs::Command::BATCH", 20)
    allow_any_instance_of(RunLog).to receive(:out_lines).and_wrap_original { |original, *args| threads << Thread.current; original.call(*args) }
    executes { |command| command.run(%w[git help -a], chdir: workspace) }
    Runs::PlanJob.perform_now(run.id)
    expect(threads.uniq).to eq([ Thread.current ])
    expect(lines.size).to be > Runs::Command::BATCH # several batches
  end

  it "ends the run failed with error on an unexpected exception, logging only its class (a message can carry a value)" do
    executes { |*| raise ArgumentError, "connection failed: password=#{secret}" }
    output = StringIO.new
    logger = ActiveSupport::Logger.new(output)
    allow(Rails).to receive(:logger).and_return(logger)
    allow(ActiveJob::Base).to receive(:logger).and_return(logger)
    allow(Rails.error).to receive(:report).and_call_original
    expect { Runs::PlanJob.perform_now(run.id) }.not_to raise_error # a run is never retried by the queue
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(lines).to eq([ "Failed: ArgumentError" ])
    # Reported to Sentry when it is set up (ADR 0019), which withholds the message.
    expect(Rails.error).to have_received(:report).with(kind_of(ArgumentError), hash_including(handled: true, source: "runs"))
    expect(output.string).to include("failed: ArgumentError")
    expect(output.string).not_to include(secret) # the worker's log neither (review R71-3)
  end

  it "ends the run as failed when its secrets can't be fetched or masked, before running anything (review R71-8)" do
    allow_any_instance_of(Runs::PlanJob).to receive(:secrets_for).and_return("pin" => "1234")
    allow_any_instance_of(Runs::PlanJob).to receive(:execute) { raise "must not run" }
    Runs::PlanJob.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(lines).to eq([ "Failed: ArgumentError" ])
  end

  it "runs a run once: a second worker, or a cancelled run, does nothing" do
    executes { |command| command.run(%w[git --version], chdir: workspace) }
    Runs::PlanJob.perform_now(run.id)
    expect { Runs::PlanJob.perform_now(run.id) }.not_to(change { run.reload.log_lines.count })
    cancelled = Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, state: "cancelled", **Run.starter_columns(operator))
    Runs::PlanJob.perform_now(cancelled.id)
    expect(cancelled.reload.log_lines).to be_empty
  end

  it "beats while a run is running, and stops when it ends" do
    stub_const("Runs::HEARTBEAT_EVERY", 0.05.seconds)
    stub_const("Runs::Command::POLL", 0.01)
    beats = []
    allow_any_instance_of(Run).to receive(:beat!).and_wrap_original { |original, *args| beats << Time.current; original.call(*args) }
    with_test_tools
    executes { |command| command.run(%w[sleep 0.6], chdir: workspace) }
    Runs::PlanJob.perform_now(run.id)
    count = beats.size
    expect(count).to be >= 3
    sleep 0.2
    expect(beats.size).to eq(count) # beats come from the running command only
  end

  it "keeps a heartbeat while running" do
    run.update_columns(state: "running", heartbeat_at: 1.hour.ago)
    expect(run.beat!(now: Time.current)).to be(true)
    expect(run.reload.heartbeat_at).to be_within(1.second).of(Time.current)
    run.update_columns(state: "succeeded")
    expect(run.beat!).to be(false)
    expect { run.beat! }.not_to(change { run.reload.heartbeat_at })
  end

  it "tells open pages: the log a batch at a time and the header on each change of state" do
    executes { |command| command.run(%w[git --version], chdir: workspace) }
    expect { Runs::PlanJob.perform_now(run.id) }
      .to have_broadcasted_to(Turbo::StreamsChannel.send(:stream_name_from, [ run, :log ])).exactly(3).times
      .and have_broadcasted_to(Turbo::StreamsChannel.send(:stream_name_from, [ run, :state ])).exactly(8).times # header, change card and a legacy tenant's two Delete cards, twice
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
      queued = Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, **Run.starter_columns(operator))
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

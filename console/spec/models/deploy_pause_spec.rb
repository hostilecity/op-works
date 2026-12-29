require "rails_helper"

# The pause a deploy sets so no run starts while two workers overlap (P1-DEPLOY, DEC-11).
RSpec.describe DeployPause do
  let(:operator) { create(:operator) }

  def run(job_type, state, parameters: {}) = Run.create!(job_type:, state:, parameters:, **Run.starter_columns(operator))

  it "pauses when nothing is applying, and resumes" do
    run("plan", "running", parameters: { "tenant" => "legacy/fleet" })
    freeze_time do
      expect(described_class.pause!(revision: "abc1234")).to have_attributes(paused: true, busy: [])
      expect(described_class.current).to have_attributes(paused_at: Time.current, revision: "abc1234")
      expect(described_class.pause!(revision: "def5678").paused).to be(true) # again, as a re-run deploy would
      expect(described_class.count).to eq(1)
    end
    expect(described_class.resume!).to be(true)
    expect(described_class.resume!).to be(false)
    expect(described_class.paused?).to be(false)
  end

  it "refuses while any run that changes infrastructure is running, naming it (R74-4)" do
    (Runs.job_types - described_class::READ_ONLY_JOB_TYPES).each do |type|
      busy = run(type, "running")
      expect(described_class.pause!(revision: nil)).to have_attributes(paused: false, busy: [ busy ])
      busy.update_columns(state: "succeeded")
    end
    expect(described_class.count).to eq(0)
  end

  it "pauses during read-only runs, and knows every job type" do
    described_class::READ_ONLY_JOB_TYPES.each { run(_1, "running") }
    expect(described_class.pause!(revision: nil).paused).to be(true)
  end

  # Every job type is in one list or the other on purpose: one that only reads and isn't in READ_ONLY_JOB_TYPES makes
  # deploys wait for nothing (postgres_read failed one, 2026-12-22), and one there that writes could be cut off.
  it "has each job type classified, as read-only or as one a deploy waits for" do
    waited_for = %w[abandon apply backup_now fleet_retire image_build postgres_maintenance postgres_upgrade pull_close pull_reconcile reboot restore restore_test
                    runner_restart service_apply service_install services_restart tenant_assign tenant_unassign volumes system_disk old_copy maintenance docker_prune power ssh_keys console_key]
    expect(described_class::READ_ONLY_JOB_TYPES & waited_for).to eq([])
    expect(described_class::READ_ONLY_JOB_TYPES + waited_for).to match_array(Runs.job_types),
                                                                 "a new job type: add it to DeployPause::READ_ONLY_JOB_TYPES if it changes nothing, or to this list"
  end

  it "ignores a flag older than the worker's stop timeout and half an hour, and the worker clears it (R74-8)" do
    expect(described_class.stale_after).to eq(3.5.hours)
    described_class.pause!(revision: nil, now: 3.hours.ago)
    expect(described_class.paused?).to be(true)
    described_class.pause!(revision: nil, now: 4.hours.ago)
    expect(described_class.paused?).to be(false)
    expect(described_class.clear_stale!).to be(true)
    expect(described_class.count).to eq(0)
    described_class.pause!(revision: nil)
    expect(described_class.clear_stale!).to be(false)
  end

  it "stops a claim while paused, under the lock claims share" do
    queued = run("plan", "queued", parameters: { "tenant" => "legacy/fleet" })
    described_class.pause!(revision: nil)
    expect { queued.claim!(worker: "w") }.to raise_error(Runs::Paused)
    expect(queued.reload.state).to eq("queued")
  end

  # On real, separate connections: in the test transaction every thread would share one, and the lock prove nothing.
  describe "with a claim in progress", :concurrency do
    self.use_transactional_tests = false

    after do
      delete_committed_audit_events
      Run.delete_all
      described_class.delete_all
      Operator.where(id: operator.id).delete_all
    end

    def elsewhere(&) = Thread.new { described_class.connection_pool.with_connection(&) }

    # Holds the claims' side of the lock until told.
    def holding
      held, release = Queue.new, Queue.new
      holder = elsewhere { described_class.transaction { described_class.take_lock(shared: true) && held.push(true) && release.pop } }
      held.pop
      yield release
    ensure
      release << true
      holder.join
    end

    # Until so many wait for an advisory lock.
    def waiting(count)
      Timeout.timeout(5) { sleep 0.01 until described_class.connection.select_value("SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND NOT granted AND database = (SELECT oid FROM pg_database WHERE datname = current_database())") == count }
    end

    it "makes a resume wait behind a pause that already waits, and removes what it set" do
      pausing = resuming = nil
      holding do |release|
        pausing = elsewhere { described_class.pause!(revision: nil).paused }
        waiting(1)
        resuming = elsewhere { described_class.resume! }
        waiting(2)
        release << true
        expect([ pausing.value, resuming.value ]).to eq([ true, true ])
      end
      expect(described_class.count).to eq(0)
    ensure
      [ pausing, resuming ].compact.each(&:join) # a failure mustn't leave a pause for the specs after it
    end

    it "resumes all the same when the lock isn't free in time, and changes no later wait" do
      stub_const("DeployPause::RESUME_WAIT", 0.2.seconds)
      described_class.pause!(revision: nil)
      holding { expect(Timeout.timeout(5) { described_class.resume! }).to be(true) }
      expect(described_class.count).to eq(0)
      expect(described_class.connection.select_value("SHOW lock_timeout")).to eq("0")
    end

    it "limits only the wait for the lock: a flag that is held for longer is still removed" do
      stub_const("DeployPause::RESUME_WAIT", 0.2.seconds)
      described_class.pause!(revision: nil)
      held, release = Queue.new, Queue.new
      holder = elsewhere { described_class.transaction { described_class.lock.find(1) && held.push(true) && release.pop } }
      held.pop
      resuming = elsewhere { described_class.resume! }
      resuming.report_on_exception = false
      expect(resuming.join(0.6)).to be_nil # three times the limit, and it waits
      release << true
      expect(resuming.value).to be(true)
      expect(described_class.count).to eq(0)
    ensure
      release << true
      holder.join
    end

    it "makes a pause wait for a real claim, so no run starts between the pause's check and its flag (R74-11)" do
      queued = run("apply", "queued")
      inside = Queue.new
      # The claim is held inside its lock (just after it took it) until the pause has had time to try.
      allow(described_class).to receive(:paused?).and_wrap_original do |original, **options|
        inside << :locked
        sleep 0.3
        original.call(**options)
      end
      claimer = Thread.new { Run.connection_pool.with_connection { queued.claim!(worker: "w") } }
      inside.pop
      result = described_class.pause!(revision: nil)
      claimer.join
      expect(queued.reload.state).to eq("running")
      expect(result.paused).to be(false) # it waited for the claim, then saw the apply it started
    end
  end
end

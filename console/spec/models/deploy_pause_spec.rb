require "rails_helper"

# The pause a deploy sets so no run starts while two workers overlap (P1-DEPLOY, DEC-11).
RSpec.describe DeployPause do
  let(:operator) { create(:operator) }

  def run(job_type, state, parameters: {}) = Run.create!(job_type:, state:, parameters:, **Run.starter_columns(operator))

  it "pauses when nothing is applying, and resumes" do
    run("plan", "running", parameters: { "project" => "fleet" })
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

  it "refuses while an apply, image build or restore is running, naming them" do
    %w[apply image_build restore_test].each do |type|
      busy = run(type, "running")
      expect(described_class.pause!(revision: nil)).to have_attributes(paused: false, busy: [ busy ])
      busy.update_columns(state: "succeeded")
    end
    expect(described_class.count).to eq(0)
  end

  it "ignores a flag older than an hour, and the worker clears it" do
    described_class.pause!(revision: nil, now: 2.hours.ago)
    expect(described_class.paused?).to be(false)
    expect(described_class.clear_stale!).to be(true)
    expect(described_class.count).to eq(0)
    described_class.pause!(revision: nil)
    expect(described_class.clear_stale!).to be(false)
  end

  it "stops a claim while paused, under the lock claims share" do
    queued = run("plan", "queued", parameters: { "project" => "fleet" })
    described_class.pause!(revision: nil)
    expect { queued.claim!(worker: "w") }.to raise_error(Runs::Paused)
    expect(queued.reload.state).to eq("queued")
  end

  # On real, separate connections: in the test transaction every thread would share one, and the lock prove nothing.
  describe "with a claim in progress", :concurrency do
    self.use_transactional_tests = false

    after do
      Run.delete_all
      described_class.delete_all
      Operator.where(id: operator.id).delete_all
    end

    it "makes a pause wait for it, so no run starts between the pause's check and its flag" do
      queued = run("apply", "queued")
      claimed = Queue.new
      claimer = Thread.new do
        Run.connection_pool.with_connection do
          Run.transaction do
            described_class.take_lock(shared: true)
            claimed << :locked
            sleep 0.3
            Run.where(id: queued.id).update_all(state: "running")
          end
        end
      end
      claimed.pop
      result = described_class.pause!(revision: nil)
      claimer.join
      expect(result.paused).to be(false) # it waited, then saw the apply the claim started
    end
  end
end

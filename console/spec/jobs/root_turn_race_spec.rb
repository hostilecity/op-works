require "rails_helper"

# The race for a root's lock (INSTANCE-REBOOT), on connections of their own, outside the test transaction: however a reboot,
# an apply and a backup arrive together, exactly one is first and the others see it.
RSpec.describe Runs::RootTurn do
  self.use_transactional_tests = false

  let(:instance) { Instance.create!(tenant: "legacy/fleet", name: "race-1", address: "module.race-1", in_git: true, in_state: true, power_state: "on") }
  let(:operator) { create(:operator) }

  before do
    Integration.transaction { Integration.for("vsphere").change!(settings: { server: "esxi.lan", user: "svc-console" }, secret: "vsphere-#{'p' * 20}", actor: Audit::SYSTEM) }
    instance
    operator
  end

  after do
    Run.where(root: "legacy/fleet").delete_all
    ChangeRequest.where(title: "Race").delete_all
    instance.destroy!
    Integration.where(provider: "vsphere").delete_all
    delete_committed_audit_events
    operator.destroy!
  end

  def change = @change ||= ChangeRequest.create!(root: "legacy/fleet", title: "Race", kind: "retire", state: "applying", files: [ { "delete" => "tf-config/projects/fleet/instance_race-2.tf" } ],
                                               plan_hash: "p" * 64, head_sha: "b" * 40, approved_plan_hash: "p" * 64, approved_head_sha: "b" * 40, approved_by_label: "o", approved_at: Time.current, **ChangeRequest.requested_by(operator))

  def apply!
    Run.create!(job_type: "apply", state: "running", root: "legacy/fleet", heartbeat_at: Time.current, parameters: { "root" => "legacy/fleet", "change_request" => change.id }, **Run.starter_columns(operator))
  end

  # The apply's turn, as its job takes it: :applies, or :parks.
  def turn(run)
    job = Runs::ApplyJob.new
    job.send(:take_turn!, change, run, instance_double(RunLog, console: nil))
    :applies
  rescue Runs::Parked
    :parks
  end

  def at_once(*work)
    gate = Concurrent::CountDownLatch.new(1)
    threads = work.map do |one|
      Thread.new do
        gate.wait
        ActiveRecord::Base.connection_pool.with_connection { one.call }
      rescue StandardError => e
        e
      end
    end
    gate.count_down
    threads.map(&:value)
  end

  it "lets exactly one of a reboot and an apply go first, every time" do
    12.times do
      run = apply!
      rebooted, applied = at_once(-> { RebootRequest.new(instance:).submit!(actor: operator) ? :reboots : :refused }, -> { turn(run) })
      expect([ rebooted, applied ]).to eq(%i[reboots parks]).or eq(%i[refused applies])
      Run.where(root: "legacy/fleet").delete_all
    end
  end

  it "makes the second wait for the first's transaction to end, not decide beside it" do
    run = apply!
    taken = Concurrent::CountDownLatch.new(1)
    first, second = at_once(
      lambda do
        Run.transaction do
          pressed = RebootRequest.new(instance:).submit!(actor: operator)
          taken.count_down
          sleep 0.3 # not committed yet
          pressed ? :reboots : :refused
        end
      end,
      -> { taken.wait && turn(run) }
    )
    expect([ first, second ]).to eq(%i[reboots parks])
  end

  it "lets exactly one of a reboot and a backup go first, and one of two reboots" do
    6.times do
      rebooted, backed = at_once(-> { RebootRequest.new(instance:).submit!(actor: operator) ? :reboots : :refused },
                                 -> { Runs.back_up_now!(tenant: "legacy/fleet", name: "race-1", actor: operator) ? :backs_up : :busy })
      expect(rebooted == :reboots ? backed : :refused).to be_a(Runs::Rebooting).or eq(:refused)
      expect([ rebooted == :reboots, backed == :backs_up ].count(true)).to eq(1)
      Run.where(root: "legacy/fleet").delete_all

      expect(at_once(*Array.new(3) { -> { RebootRequest.new(instance:).submit!(actor: operator) ? 1 : 0 } }).sum).to eq(1)
      Run.where(root: "legacy/fleet").delete_all
    end
  end
end

require "rails_helper"

# Who goes first on a tenant's root (INSTANCE-REBOOT): of a reboot and an apply, the earlier. The apply parks before its
# merge, or before its first plan when it is merged already, and always goes on afterwards; a reboot is refused only by
# what was there before it.
RSpec.describe Runs::RootTurn do
  include_context "terraform stand-ins"
  include_context "a rebooting instance"

  let(:merge_sha) { "c" * 40 }
  let(:plan) { Runs::TerraformPlan.new(fleet_plan_with("old", "delete")) }
  let!(:web) { rebootable!("web-1", tenant: "legacy/fleet") }
  let!(:db) { rebootable!("db-1", tenant: "legacy/fleet") }
  # A retire of old, another instance of web-1's and db-1's root.
  let(:change) { retire! }
  let!(:merge) do
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
  end

  def retire!(**attributes)
    ChangeRequest.create!(root: "legacy/fleet", title: "Retire old", state: "waiting_for_approval", plan_hash: plan.fingerprint, head_sha: "b" * 40, base_sha: main_sha,
                          pr_number: 42, branch: "console/change-1", files: [ { "delete" => "tf-config/projects/fleet/instance_old.tf" } ], kind: "retire",
                          **ChangeRequest.requested_by(operator), **attributes)
  end

  def approve(change = self.change)
    expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
    change.reload.apply_run
  end

  def apply(run)
    Runs::ApplyJob.perform_now(run.id)
    run.reload
  end

  def stops(instance = web) = RebootRequest.new(instance: instance.reload).stop&.short

  before do
    access!
    plan_json(plan.instance_variable_get(:@plan))
    answer("head", merge_sha)
    stub_ci(ci_passed)
  end

  def ansible!(type, instance: "web-1", state: "running", **attributes)
    Run.create!(job_type: type, parameters: { "tenant" => "legacy/fleet", "instance" => instance }, root: "legacy/fleet", state:, queued_job_id: SecureRandom.uuid, **Run.starter_columns(operator), **attributes)
  end

  describe "a reboot there first" do
    it "parks the apply of another instance before its merge, saying why, and lets it go on once the reboot ended" do
      reboot = press(web)
      run = apply(approve)
      expect(run).to have_attributes(state: "running", parked?: true, summary: "Waiting for web-1's reboot to end first.", turn_roots: nil)
      expect(merge).not_to have_been_requested
      expect(tool_calls("terraform")).to be_empty if fake.join("calls").file?
      expect(change.reload).to have_attributes(state: "applying", apply_wait: "reboot", rejectable_while_waiting?: true)
      expect(ChangePage.new(change).progress).to eq("Waiting for web-1's reboot to end first.")

      2.times do
        travel_to(run.reload.parked_until)
        apply(run)
      end
      expect(run).to be_parked
      expect(lines(run)).to eq([ "Waiting for web-1's reboot to end first." ]) # said once

      expect(perform(reboot)).to have_attributes(state: "succeeded") # the apply parked for it didn't refuse it
      travel_to(run.reload.parked_until) if run.parked_until > Time.current
      expect(apply(run)).to have_attributes(state: "succeeded", turn_roots: [ "legacy/fleet" ], ci_wait: nil)
      expect(change.reload).to have_attributes(state: "applied", merge_sha:)
      expect(merge).to have_been_requested.once
      expect(stops).to be_nil # an ended apply holds nothing
    end

    it "waits the same for a restart of the containers of the instance it changes, or a clean-up of its images, not of another's (SERVICE-TABS-DOCKER)" do
      other = ansible!("services_restart")
      { "services_restart" => "Waiting for the container restart on old to end first.", "docker_prune" => "Waiting for the image clean-up on old to end first." }.each do |type, words|
        first = ansible!(type, instance: "old")
        run = change.reload.apply_run || approve
        travel_to(run.parked_until) if run.parked_until
        expect(apply(run)).to have_attributes(parked?: true, summary: words)
        expect(change.reload).to have_attributes(apply_wait: "docker", rejectable_while_waiting?: true)
        expect(ChangePage.new(change).progress).to eq(words)
        first.update_columns(state: "succeeded")
      end
      expect(merge).not_to have_been_requested
      run = change.reload.apply_run
      travel_to(run.parked_until)
      expect(apply(run)).to have_attributes(state: "succeeded")
      expect(other.reload.state).to eq("running")
    end

    it "lets every kind of ending free the apply: failed, interrupted, never queued, and its job lost by the queue" do
      endings = {
        "not_rebooted" => lambda do |run|
          allow(guest).to receive(:power_state).and_return("poweredOff")
          perform(run)
        end,
        "interrupted" => ->(run) { [ run.claim!(worker: "w"), travel(3.minutes), Runs.recover_interrupted! ] },
        "not_queued" => ->(run) { [ run.update_columns(queued_job_id: nil), travel(20.minutes), Runs.recover_interrupted! ] }
      }
      run = approve
      endings.each do |reason, ending|
        reboot = press(web)
        travel_to(run.parked_until) if run.reload.parked? && run.parked_until > Time.current
        expect(apply(run)).to be_parked
        run.update_columns(heartbeat_at: 1.day.from_now) # its job is pending in the queue, which specs don't have
        ending.call(reboot)
        expect(reboot.reload.failure_reason).to eq(reason)
        expect(Reboot.on([ "legacy/fleet" ])).to be_empty
      end
      travel_to([ run.parked_until, Time.current ].max)
      expect(apply(run).state).to eq("succeeded")
    end

    it "ends a reboot still queued after 15 minutes, freeing the apply behind it, and leaves a younger one" do
      run = approve
      old = press(web)
      expect(apply(run)).to be_parked
      run.update_columns(heartbeat_at: 1.day.from_now) # its job is pending in the queue, which specs don't have
      travel 14.minutes
      young = press(db)
      expect(Runs.recover_interrupted!).to eq(0)
      travel 2.minutes
      expect(Runs.recover_interrupted!).to eq(1)
      expect(old.reload).to have_attributes(state: "failed", failure_reason: "not_rebooted", summary: "web-1 was not rebooted: it waited too long.")
      expect(Reboot.shown(web)).to have_attributes(outcome: "not_rebooted", retry?: true)
      expect(perform(old)).to have_attributes(state: "failed") # its job, late, does nothing
      expect(guest).not_to have_received(:reboot)
      expect(young.reload).to be_queued
      perform(young)
      expect(apply(run).state).to eq("succeeded")
    end

    it "ends an old Check again too, which leaves what it looks at unknown" do
      restarts(up: 5000)
      reboot(web)
      look = RebootRequest.new(instance: web).check_again!(actor: operator)
      travel 16.minutes
      Runs.recover_interrupted!
      expect(look.reload).to have_attributes(state: "failed", failure_reason: "lost")
      expect(Reboot.shown(web)).to have_attributes(outcome: "lost", check_again?: true)
    end

    it "leaves one the worker took as it was being ended" do
      reboot = press(web)
      travel 16.minutes
      allow(Run).to receive(:lock).and_wrap_original do |original|
        Run.where(id: reboot.id).update_all(state: "running", heartbeat_at: Time.current)
        original.call
      end
      expect(Reboot.expire!).to eq(0)
      expect(reboot.reload).to be_running
    end

    it "ends a queued reboot whose job the queue lost, and only that one" do
      solid_queue_jobs_table
      SolidQueue::Job.connection.create_table(:solid_queue_failed_executions) { |t| t.bigint :job_id }
      SolidQueue::FailedExecution.reset_column_information
      reboot = press(web)
      solid_queue_job(reboot)
      Runs.recover_interrupted!
      expect(reboot.reload).to be_queued # waits its turn
      SolidQueue::Job.connection.execute("INSERT INTO solid_queue_failed_executions (job_id) SELECT id FROM solid_queue_jobs")
      expect(Runs.recover_interrupted!).to eq(1)
      expect(reboot.reload).to have_attributes(state: "failed", failure_reason: "not_queued")
      expect(lines(reboot)).to eq([ "Not started: its job was lost while it waited." ])
    ensure
      SolidQueue::FailedExecution.connection.schema_cache.clear_data_source_cache!("solid_queue_failed_executions")
      SolidQueue::FailedExecution.reset_column_information
    end

    it "parks one merged already before its first plan, and an apply that waited for CI meanwhile" do
      change.update!(merge_sha:, merged_at: 1.hour.ago, head_sha: merge_sha)
      reboot = press(db)
      run = apply(approve)
      expect(run).to be_parked
      expect(change.reload).to have_attributes(apply_wait: "reboot", rejectable_while_waiting?: false)
      expect(fake.join("calls")).not_to exist
      perform(reboot)
      travel_to(run.parked_until) if run.parked_until > Time.current
      expect(apply(run).state).to eq("succeeded")
    end

    it "comes first over an apply approved before it that still waits for CI" do
      stub_ci([ { status: "in_progress" } ], ci_passed)
      run = apply(approve)
      expect(change.reload.apply_wait).to eq("pending")
      reboot = press(web)
      expect(reboot).to be_present
      travel_to(run.reload.parked_until)
      expect(apply(run).summary).to eq("Waiting for web-1's reboot to end first.")
      expect(perform(reboot).state).to eq("succeeded")
    end

    it "lets a change that waits for approval be approved, and one be opened: neither refuses it" do
      waiting = change
      reboot = press(web)
      run = approve(waiting)
      ansible!("services_restart", state: "queued")
      ansible!("backup_check", state: "queued")
      ansible!("restore", state: "queued") # queued behind it on the instance's key
      expect(perform(reboot).state).to eq("succeeded")
      expect(run.reload).to be_queued
    end

    it "doesn't hold an apply for Check again, or for a reboot in another tenant" do
      restarts(up: 5000)
      reboot(web)
      RebootRequest.new(instance: web).check_again!(actor: operator)
      press(rebootable!("app-1", tenant: "app"))
      expect(apply(approve).state).to eq("succeeded")
    end

    it "refuses a backup started from the console, which has a key of its own, until it ended" do
      reboot = press(web)
      expect { Runs.back_up_now!(tenant: "legacy/fleet", name: "web-1", actor: operator) }.to raise_error(Runs::Rebooting, "web-1 is rebooting: back it up when that's done.")
      expect(Runs.back_up_now!(tenant: "legacy/fleet", name: "db-1", actor: operator)).to be_present
      perform(reboot)
      expect(Runs.back_up_now!(tenant: "legacy/fleet", name: "web-1", actor: operator)).to be_present
    end

    it "keeps a change rejected while it waits rejected" do
      press(web)
      run = apply(approve)
      expect(change.reload.reject!(actor: operator)).to be(true)
      travel 1.minute
      expect(apply(run)).to have_attributes(state: "cancelled", turn_roots: nil)
      expect(merge).not_to have_been_requested
    end
  end

  describe "an apply there first" do
    # What a reboot of either instance finds while the apply is past its wait: at its plan, which reads every instance.
    it "refuses a reboot of any instance in the root from its merge to its end, and is over after" do
      seen = []
      allow_any_instance_of(Runs::ApplyJob).to receive(:merge!).and_wrap_original do |original, *args|
        seen << stops(web) << stops(db) << press(web)
        original.call(*args)
      end
      allow_any_instance_of(Runs::ApplyJob).to receive(:terraform_apply).and_wrap_original do |original, *args|
        seen << stops(db)
        original.call(*args)
      end
      expect(apply(approve).state).to eq("succeeded")
      expect(seen).to eq([ "Reboot after [old's retire]", "Reboot after [old's retire]", nil, "Reboot after [old's retire]" ])
      expect(press(web)).to be_present
    end

    it "stops, touching nothing, when its run was ended just before its turn" do
      run = approve
      allow_any_instance_of(Runs::ApplyJob).to receive(:take_turn!).and_wrap_original do |original, *args|
        Run.where(id: run.id).update_all(state: "failed", failure_reason: "interrupted")
        original.call(*args)
      end
      apply(run)
      expect(run).to have_attributes(state: "failed", failure_reason: "interrupted")
      expect(merge).not_to have_been_requested
    end

    it "frees the root when its worker is killed" do
      allow_any_instance_of(Runs::ApplyJob).to receive(:merge!).and_raise(worker_killed)
      run = approve
      expect { apply(run) }.to raise_error(worker_killed)
      expect(stops).to eq("Reboot after [old's retire]")
      travel 3.minutes
      Runs.recover_interrupted!
      expect(stops).to be_nil
    end
  end

  # A services change shares its instance's ansible key; one of a tunnel also applies the root.
  it "gives a services change a turn on the root only when it applies the root's Terraform" do
    job = Runs::ServiceApplyJob.new
    services = ->(tunnel) { instance_double(ChangeRequest, kind: "services", tunnel?: tunnel, roots: [ "legacy/fleet" ]) }
    expect([ job.send(:turn_roots, services.(false)), job.send(:turn_roots, services.(true)) ]).to eq([ [], [ "legacy/fleet" ] ])
  end

  it "takes a move's locks sorted, whatever the order of its roots, so two moves can't wait for each other" do
    asked = []
    allow(Run.connection).to receive(:execute).and_wrap_original { |original, sql, *rest| asked << sql[/root_turn:[^']+/] && original.call(sql, *rest) }
    Run.transaction { described_class.take([ "legacy/fleet", "app", "network" ]) }
    Run.transaction { described_class.take([ "app", "legacy/fleet", "network" ]) }
    expect(asked.compact.each_slice(3).to_a.uniq).to eq([ [ "root_turn:tf-config/projects/fleet", "root_turn:tf-config/projects/network", "root_turn:tf-config/tenants/app" ] ])
  end
end

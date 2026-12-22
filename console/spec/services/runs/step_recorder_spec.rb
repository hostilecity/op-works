require "rails_helper"

# The steps of a change's run, recorded beside the work and never in its way (CHANGE-STEPS, FR-S.6).
RSpec.describe Runs::StepRecorder do
  let(:operator) { create(:operator) }
  let(:change) do
    ChangeRequest.create!(root: "legacy/fleet", title: "Retire db-1", kind: "retire", files: [ { "delete" => "tf-config/projects/fleet/instance_db-1.tf" } ], **ChangeRequest.requested_by(operator))
  end
  let(:run) { Runs.start!(job_type: "propose", parameters: { root: "legacy/fleet", change_request: change.id }, actor: operator) }
  let(:log) { RunLog.new(run) }
  let(:steps) { described_class.new(run) }

  it "ends a step when the next starts, each with the numbers of its log lines and none of their text" do
    log.console("one")
    steps.start(:final_checks)
    log.console("two")
    log.console("three")
    steps.start(:delete_instance)
    steps.start(:delete_instance) # the same one goes on
    log.console("four")
    steps.done
    first, second = change.steps.to_a
    expect(first).to have_attributes(name: "final_checks", state: "done", first_line: 2, last_line: 3, started_at: be_present, finished_at: be_present, run:)
    expect(second).to have_attributes(name: "delete_instance", state: "done", first_line: 4, last_line: 4)
    expect(ChangeStep.all.to_json).not_to match(/two|three|four/)
  end

  it "does nothing without a step to end, or a follow-up to name" do
    expect([ steps.done, steps.failed, steps.following(:check_volumes, run, root: "legacy/fleet") ]).to all(be_nil)
    expect(ChangeStep.count).to eq(0)
  end

  it "raises nothing and spoils no transaction of the caller's when the database refuses a step, logging only the error's class" do
    allow(Rails.logger).to receive(:error)
    connection = ActiveRecord::Base.connection
    allow(steps).to receive(:line) { connection.execute("SELECT no_such_column") }
    ChangeRequest.transaction do
      change.update!(title: "Still saved")
      expect(steps.start(:final_checks)).to be_nil
      expect(connection.select_value("SELECT 1")).to eq(1) # the transaction goes on
    end
    expect(change.reload.title).to eq("Still saved")
    expect(ChangeStep.count).to eq(0)
    expect(Rails.logger).to have_received(:error).with("[runs] a step of run #{run.id} wasn't recorded: ActiveRecord::StatementInvalid")
  end

  it "raises nothing for a name it doesn't know, or without a run" do
    expect(steps.start("made up")).to be_nil
    expect(described_class.new(nil).start(:final_checks)).to be_nil
    expect(ChangeStep.count).to eq(0)
  end

  it "names the run a step follows: the one started, or else the latest for that instance or tenant" do
    Runs.start!(job_type: "volumes", parameters: { tenant: "legacy/fleet", instance: "web-1" }, actor: operator)
    busy = Runs.start!(job_type: "volumes", parameters: { tenant: "legacy/fleet", instance: "db-1" }, actor: operator)
    steps.follows(:grow_filesystem)
    steps.following(:grow_filesystem, nil, root: "legacy/fleet", instance: "db-1")
    expect(change.steps.last).to have_attributes(name: "grow_filesystem", state: "follows", run: busy)
    steps.follows(:assign_interface)
    steps.following(:assign_interface, nil, root: "fleet")
    expect(change.steps.reload.last).to have_attributes(run: nil, note: nil)
  end

  describe "a run that was on its way already" do
    let!(:busy) { Runs.start!(job_type: "volumes", parameters: { tenant: "legacy/fleet", instance: "db-1" }, actor: operator) }

    before do
      steps.start(:final_checks)
      steps.done
      steps.follows(:grow_filesystem)
    end

    def named
      steps.following(:grow_filesystem, nil, root: "legacy/fleet", instance: "db-1")
      change.steps.reload.last
    end

    def ran(from, to = nil) = busy.update_columns(state: to ? "succeeded" : "running", started_at: from, finished_at: to)

    it "is the step's when it started after the apply finished, whatever it came to since" do
      ran(1.second.from_now, 2.seconds.from_now)
      expect(named).to have_attributes(run: busy, note: nil)
    end

    it "isn't when it started before, and the step says another was going" do
      ran(1.minute.ago)
      expect(named).to have_attributes(run: nil, note: "another_going")
    end

    it "isn't when it had started before and ended meanwhile" do
      ran(1.minute.ago, 1.second.from_now)
      expect(named).to have_attributes(run: nil, note: "another_going")
    end

    it "isn't one that ended before the apply did, which nothing waited for" do
      ran(2.minutes.ago, 1.minute.ago)
      expect(named).to have_attributes(run: nil, note: nil)
    end

    it "isn't one that runs while when the apply finished isn't known" do
      change.steps.first.update!(state: "running", finished_at: nil)
      ran(1.second.from_now)
      expect(named).to have_attributes(run: nil, note: "another_going")
    end
  end

  it "takes only this change's install of services for its own, not another instance's of the tenant" do
    others = ChangeRequest.create!(root: "legacy/fleet", title: "Retire web-1", kind: "retire", files: [ { "delete" => "tf-config/projects/fleet/instance_web-1.tf" } ], **ChangeRequest.requested_by(operator))
    mine, = [ change, others ].map { Run.create!(job_type: "service_install", state: "queued", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "change_request" => _1.id }, **Run.starter_columns(operator)) }
    steps.follows(:install_services)
    steps.following(:install_services, nil, root: "legacy/fleet")
    expect(change.steps.last.run).to eq(mine)
  end
end

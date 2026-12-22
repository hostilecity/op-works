# Recording a change's steps never changes the work (CHANGE-STEPS). Every example of the jobs that record them runs here
# with each record call failing, against the same expectations as before steps were recorded: whatever they assert of the
# change, its runs, the commands, the log and the guest holds with none of it stored. The examples tagged :records_steps, one or
# more in each of those files, run with the recording working, and assert what it stored.
module BrokenSteps
  FILES = %r{/spec/jobs/(?:\w+_jobs?|fleet_agent_service|services_check_approve)_spec\.rb\z}

  def self.break!(example_group)
    example_group.allow(ChangeStep).to example_group.receive(:transaction).and_raise(ActiveRecord::StatementInvalid, "a step can't be recorded")
  end
end

RSpec.configure do |config|
  config.before do |example|
    next if ENV["RECORD_STEPS"] || example.metadata[:records_steps]

    BrokenSteps.break!(self) if BrokenSteps::FILES.match?(File.expand_path(example.metadata[:absolute_file_path].to_s))
  end
end

module ChangeStepsHelpers
  # The steps recorded of an attempt at change (its latest apply unless run says which), as "name state note".
  def steps_of(change, run: nil)
    ChangeStep.where(change_request: change, apply_run_id: (run || change.reload.apply_run).id).order(:id).map { |step| [ step.name, step.state, step.note ].compact.join(" ") }
  end
end

RSpec.configure { |config| config.include ChangeStepsHelpers }

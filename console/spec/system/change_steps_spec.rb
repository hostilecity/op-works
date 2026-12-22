require "rails_helper"

# A change's steps, live (CHANGE-STEPS): a refresh moves the list on and leaves the log being read open, with its own
# lines only. Lines and refreshes arrive here as the worker's broadcasts bring them, through Turbo itself.
RSpec.describe "A change's steps, live", type: :system do
  let(:operator) { Operator.find_by!(email: "operator@example.com") }
  let(:change) { ChangeRequest.create!(root: "legacy/fleet", title: "Retire db-1", kind: "retire", files: [ { "delete" => "tf-config/projects/fleet/instance_db-1.tf" } ], **ChangeRequest.requested_by(operator)) }
  let(:run) { Run.create!(job_type: "apply", state: "running", root: "legacy/fleet", started_at: 1.minute.ago, parameters: { "root" => "legacy/fleet", "change_request" => change.id }, **Run.starter_columns(operator)) }
  let(:recorder) { Runs::StepRecorder.new(run) }

  before do
    sign_in_in_browser
    infrastructure_app!("example/infra", actor: operator)
    change.update_columns(state: "applying", apply_run_id: run.id, approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40, approved_at: 1.minute.ago, approved_by_label: operator.email)
  end

  def line!(position) = RunLogLine.create!(run:, position:, stream: "out", text: "line #{position}")

  def turbo(stream) = page.execute_script("Turbo.renderStreamMessage(arguments[0])", stream)

  def refresh = turbo(%(<turbo-stream action="refresh"></turbo-stream>))

  it "keeps the log being read open as the step ends, and counts the running step's time" do
    line!(1)
    recorder.start(:final_checks)
    line!(2)
    visit change_request_path(change)
    expect(page).to have_no_css("[role=log]", visible: :all) # loaded only when opened
    find("#step_final_checks summary").click
    expect(page).to have_css("#step_final_checks [role=log] li", text: "line 2", count: 1)
    expect(page).to have_checked_field("Auto-scroll")
    before = find("#step_final_checks .tm").text
    expect(page).to have_css("#step_final_checks .tm", text: /\A(?!#{before}\z)\d+s\z/)

    html = ApplicationController.render(partial: "runs/log_lines", locals: { lines: [ line!(3) ] })
    turbo(%(<turbo-stream action="append" target="run_#{run.id}_log"><template>#{html}</template></turbo-stream>))
    expect(page).to have_css("#step_final_checks [role=log] li", count: 2)
    recorder.start(:delete_instance)
    line!(4)
    refresh
    expect(page).to have_css("#step_final_checks.done details[open] #step_final_checks_log li", count: 2)
    expect(page).to have_css("#step_delete_instance.run")
    find("#step_delete_instance summary").click
    expect(page).to have_css("#step_delete_instance [role=log] li", text: "line 4", count: 1)
    expect(find("#change_steps [role=status]", visible: :all).text(:all)).to eq("Delete db-1: in progress")
  end
end

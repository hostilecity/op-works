require "rails_helper"

# The parts of a page that its worker says have changed (LivePart, LOCAL-TIME): the page fetches them, so their times stay in
# the reader's zone, and what was typed or opened beside them stays.
RSpec.describe "Parts of a page that change on the worker", type: :system do
  let(:operator) { Operator.find_by!(email: "operator@example.com") }

  before do
    sign_in_in_browser
    operator.update!(time_zone: "Asia/Tokyo")
  end

  def there(time) = time.in_time_zone("Asia/Tokyo").strftime("%-d %b %H:%M")

  def times = all("#run_facts time").map(&:text)

  def connected = expect(page).to(have_css("turbo-cable-stream-source[connected]", visible: :all))

  it "keep a run's header in the reader's zone as it changes, time after time" do
    run = Run.create!(job_type: "plan", root: "legacy/fleet", parameters: { "root" => "legacy/fleet" }, **Run.starter_columns(operator))
    visit run_path(run)
    connected
    expect(times).to eq([ there(run.created_at) ])
    find("#technical_details summary").click
    run.claim!(worker: "w")
    expect(page).to have_css("#run_#{run.id}_header", text: "Running")
    expect(times).to eq([ there(run.reload.started_at) ])
    run.finish!("succeeded")
    expect(page).to have_css("#run_#{run.id}_header", text: "Done")
    expect(times).to eq([ there(run.started_at) ])
    expect(page).to have_no_text("UTC")
    expect(page).to have_css("#technical_details[open]")
  end

  it "keep an integration's last test in the reader's zone, and what is typed beside it" do
    integration = Integration.for("fleet_cmdb").tap(&:save!)
    visit edit_integration_path("fleet_cmdb")
    connected
    field = first("main input[type=text], main input[type=url]")
    field.fill_in with: "https://typed.example.com"
    run = Run.create!(job_type: "integration_check", parameters: { "integration" => "fleet_cmdb" }, state: "failed", failure_reason: "error", finished_at: Time.current, **Run.starter_columns(operator))
    integration.update!(last_check_run: run)
    LivePart.reload(integration, :check, ActionView::RecordIdentifier.dom_id(integration, :check_frame))
    expect(page).to have_css("##{ActionView::RecordIdentifier.dom_id(integration, :check)} time", text: there(run.created_at))
    expect(field.value).to eq("https://typed.example.com")
  end

  it "lead to the sign-in once the session has ended" do
    run = Run.create!(job_type: "plan", root: "legacy/fleet", parameters: { "root" => "legacy/fleet" }, **Run.starter_columns(operator))
    visit run_path(run)
    connected
    OperatorSession.delete_all
    run.claim!(worker: "w")
    expect(page).to have_button("Sign in with Google")
  end
end

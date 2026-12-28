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

  it "let a legacy tenant's root be checked again once it was read, and keep the name typed under it" do
    state_bucket!(actor: operator)
    tenant = Tenant.find_by!(key: "legacy/fleet")
    plan = ->(state) { Run.create!(job_type: "plan", root: tenant.key, parameters: { "root" => tenant.key }, state:, summary: "No changes.", heartbeat_at: Time.current, **Run.starter_columns(operator)) }
    tenant.update!(root_resources: 0, root_checked_at: 1.hour.ago, root_check_run: plan.("succeeded"), root_files: %w[backend.tf providers.tf variables.tf], root_port_groups: [])
    run = plan.("running")
    visit legacy_tenant_path("fleet", tab: "settings")
    connected
    expect(page).to have_button("Checking…", disabled: true)
    find("#confirm_legacy_tenant_name").fill_in with: "fle"
    tenant.update!(root_check_run: run, root_checked_at: Time.current)
    run.finish!("succeeded")
    expect(page).to have_button("Check again").and have_no_button("Checking…", disabled: :all)
    expect(find("#confirm_legacy_tenant_name").value).to eq("fle")

    run = plan.("running")
    visit legacy_tenant_path("fleet", tab: "settings")
    connected
    tenant.update!(root_resources: 2) # it can't be deleted after all: the whole card says so
    run.finish!("succeeded")
    expect(page).to have_css("#legacy_delete_refused").and have_button("Check again")
    expect(page).to have_no_css("#confirm_legacy_tenant_name")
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

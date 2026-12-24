require "rails_helper"

# A container's logs in the browser (SERVICE-TABS-DOCKER): the dialog, the code, the worker in a thread of its own handing
# the lines over, and that they are gone with the dialog. ssh is a stand-in that prints what the instance's script would.
RSpec.describe "Docker tab", type: :system do
  let!(:web) { docker_instance! }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:totp_secret) { enrol_second_factor(Operator.find_by!(email: "operator@example.com")).first }

  before do
    docker_access!
    docker_read!
    fake.join("ssh").write("#!/bin/sh\ncat '#{fake}/answer'\n")
    fake.join("ssh").chmod(0o755)
    says([ [ "2026-12-23T14:01:58", 'Parameters: {"token"=>"abc", "id"=>"8812"}' ], [ "2026-12-23T14:02:09", "<b>MARKER-LINE</b> error" ] ])
    stub_const("Runs::AnsibleWork::KNOWN_HOSTS", -> { fake.join("known/hosts") })
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/bin:/bin"))
    allow(Runs::ContainerLogsJob).to receive(:perform_later) do |id|
      @worker = Thread.new { Rails.application.executor.wrap { Runs::ContainerLogsJob.perform_now(id) } }
      instance_double(ActiveJob::Base, job_id: SecureRandom.uuid)
    end
    sign_in_in_browser
  end

  after do
    @worker&.join(5)
    FileUtils.rm_rf(fake)
  end

  # A read goes to a worker and back, longer than the two seconds a page has.
  around { |example| Capybara.using_wait_time(20) { example.run } }

  def says(lines) = fake.join("answer").write({ lines:, more: false }.to_json)

  it "asks for a code, shows the lines to this page alone, reads again, and closing takes them away" do
    code = totp_code(totp_secret)
    visit instance_path(web, tab: "docker")
    find_by_id("container_postgres_logs").click
    expect(page).to have_text("Enter your code to see postgres's logs on web-1")
    expect(Run.where(job_type: "container_logs")).to be_empty
    page.driver.browser.keyboard.type(code)
    expect(page).to have_css(".docker-logs", text: "<b>MARKER-LINE</b> error")
    expect(page).to have_css(".docker-logs .rd", text: "[hidden]", count: 1)
    expect(page).to have_no_text("abc")

    says([ [ "2026-12-23T14:05:00", "MARKER-LATER" ] ])
    select "Last 1,000 lines", from: "logs_lines" # no code again, for eight hours
    expect(page).to have_css(".docker-logs", text: "MARKER-LATER")
    expect(page).to have_select("logs_lines", selected: "Last 1,000 lines")
    @worker.join # the lines arrive before the run is marked finished
    expect(Run.where(job_type: "container_logs").order(:id).pluck(:state, :parameters).map { [ _1, _2["lines"] ] }).to eq([ [ "succeeded", 200 ], [ "succeeded", 1000 ] ])

    page.driver.browser.keyboard.type(:Escape)
    expect(page).to have_no_css("#docker_dialog")
    expect(page.html).not_to include("MARKER")
    within(".tab-bar") { click_on "Settings" }
    expect(page).to have_css(".settings")
    page.go_back
    expect(page).to have_css("#docker_tab")
    expect(page.html).not_to include("MARKER")
  end

  it "says so when the instance doesn't answer, and can be asked again" do
    totp_secret
    allow(ContainerLogs).to receive(:asks_code?).and_return(false)
    fake.join("ssh").write("#!/bin/sh\nexit 255\n")
    visit instance_path(web, tab: "docker", dialog: "logs", container: "postgres")
    expect(page).to have_css("#logs_problem", text: "web-1 can't be reached.")
    expect(page).to have_button("Read again")
  end

  it "restarts one from its dialog" do
    visit instance_path(web, tab: "docker")
    find("[aria-label='Actions for kamal-proxy']").click
    find_by_id("container_kamal-proxy_restart").click
    expect(page).to have_css("#docker_dialog:modal")
    page.driver.browser.keyboard.type(:Escape)
    expect(page).to have_no_css("#docker_dialog")
    expect(page.evaluate_script("document.activeElement.getAttribute('aria-label')")).to eq("Actions for kamal-proxy") # closed again, so its button has the focus
    find("[aria-label='Actions for kamal-proxy']").click
    find_by_id("container_kamal-proxy_restart").click
    within("#docker_dialog") { click_on "Restart" }
    expect(page).to have_css("#docker_restart_line", text: "Restarting kamal-proxy…")
    expect(Run.find_by!(job_type: "services_restart").parameters).to include("container" => "kamal-proxy")
  end
end

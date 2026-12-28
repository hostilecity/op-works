require "rails_helper"

# The GitHub runner's dialogs as they are filled in (RUNNER-REGISTRATION-SCOPE; runner_target_controller.js): One repository shows the
# chosen account's repositories, and an organization shows itself.
RSpec.describe "The GitHub runner's dialog", type: :system do
  let(:operator) { Operator.find_by!(email: "operator@example.com") }
  let(:vm) { Instance.create!(tenant: "ci", name: "ci-1", address: "module.ci-1", in_git: true, in_state: true, network: "tenant", power_state: "on", dns_name: "ci-1.example.net", family: "debian13", observed_at: Time.current) }
  let(:repositories) { find_field("Repository").all("option").map(&:text) }

  before do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    new_tenant!("ci", posture: "protected", root_written: true, interface_identifier: "opt8")
    sign_in_in_browser
    vm_access!
    github_app!(actor: operator)
  end

  def services!(**services) = InstanceService.create!(tenant: "ci", name: vm.name, state: "generated", services: { "docker" => {}, **services.stringify_keys }, commit_sha: "a" * 40, synced_at: Time.current)

  def install!(width: 1400)
    services!
    page.driver.browser.resize(width:, height: 900)
    visit instance_path(vm, tab: "services", install: "github_runner")
  end

  [ 1400, 390 ].each do |width|
    it "shows the account's repositories once One repository is chosen, #{width} wide, beside what the tenant can't reach" do
      install!(width:)
      expect(page).to have_css("#reach_part").and have_no_field("Repository")
      choose "One repository", allow_label_click: true
      expect(repositories).to eq(%w[example-org/api example-org/infra example-org/web-app])
      expect(accessibility_problems).to eq([])
      choose "The whole organization", allow_label_click: true
      expect(page).to have_no_field("Repository")
    end
  end

  it "shows them with nothing left to reach, and opens the change for the one chosen" do
    allow_any_instance_of(ServiceReach).to receive(:rows).and_return([]) # rubocop:disable RSpec/AnyInstance
    install!
    expect(page).to have_no_css("#reach_part", visible: :all)
    select "jane-doe · User", from: "Account"
    expect(page).to have_no_text("The whole organization").and have_checked_field("One repository")
    expect(repositories).to eq(%w[jane-doe/dotfiles jane-doe/side-project])
    select "jane-doe/side-project", from: "Repository"
    fill_in "Labels", with: "deploy"
    find("#service_dialog").click_button("Install")
    expect(page).to have_no_css("#service_dialog")
    expect(ChangeRequest.sole.files.first.dig("services", "services", "github_runner", "target")).to eq("repo:jane-doe/side-project")
  end

  it "never leaves another account's repository chosen where the account has none" do
    github_app!(actor: operator, accounts: { "example-org" => [ "Organization", [] ], "jane-doe" => [ "User", %w[jane-doe/side-project] ] })
    install!
    choose "One repository", allow_label_click: true
    expect(find_field("Repository").value).to be_blank
    fill_in "Labels", with: "deploy"
    find("#service_dialog").click_button("Install")
    expect(page).to have_css("#service_dialog [role=alert]")
    expect(ChangeRequest.count).to eq(0)
  end

  it "says what a changed registration does to the runners" do
    services!(github_runner: { "target" => "org:example-org", "runners" => 1, "labels" => %w[deploy], "user" => "runner" })
    visit instance_path(vm, tab: "github_runner", edit: "github_runner")
    choose "One repository", allow_label_click: true
    expect(repositories.first).to eq("example-org/api")
    expect(page).to have_text("Each runner re-registers after its running job.")
    choose "The whole organization", allow_label_click: true
    expect(page).to have_no_text("re-registers")
    fill_in "Runners", with: "2"
    expect(page).to have_text("ci-1-2 is added.")
  end

  # A controller with a method of one of these names never starts: Stimulus uses them itself.
  it "has no controller with a method that Stimulus needs for itself" do
    own = /^  (?:static |async |get |set )*(?:scope|context|application|element|identifier|data|targets|outlets|classes|dispatch)\s*\(/
    expect(Rails.root.glob("app/javascript/controllers/**/*.js").select { own.match?(_1.read) }.map { _1.basename.to_s }).to eq([])
  end
end

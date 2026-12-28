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
      expect(repositories).to eq([ "Choose a repository", *%w[example-org/api example-org/infra example-org/web-app] ])
      expect(find_field("Repository").value).to eq("")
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
    expect(repositories).to eq([ "Choose a repository", *%w[jane-doe/dotfiles jane-doe/side-project] ])
    fill_in "Labels", with: "deploy"
    find("#service_dialog").click_button("Install") # the browser asks for a repository first
    expect(find_field("Repository").evaluate_script("this.validity.valueMissing")).to be(true)
    expect(ChangeRequest.count).to eq(0)
    select "jane-doe/side-project", from: "Repository"
    find("#service_dialog").click_button("Install")
    expect(page).to have_no_css("#service_dialog")
    expect(ChangeRequest.sole.files.first.dig("services", "services", "github_runner", "target")).to eq("repo:jane-doe/side-project")
  end

  it "never leaves another account's repository chosen where the account has none" do
    github_app!(actor: operator, accounts: { "example-org" => [ "Organization", [] ], "jane-doe" => [ "User", %w[jane-doe/side-project] ] })
    install!
    choose "One repository", allow_label_click: true
    expect(repositories).to eq([ "No repositories" ])
    expect(page).to have_link("Give the app access", href: "https://github.com/organizations/example-org/settings/installations/5001")
    select "jane-doe · User", from: "Account"
    expect(page).to have_link("Give the app access", href: "https://github.com/settings/installations/5002")
  end

  it "brings the list again with Refresh, keeping what was typed and chosen" do
    install!
    fill_in "Labels", with: "deploy"
    fill_in "Runners", with: "3"
    select "jane-doe · User", from: "Account"
    select "jane-doe/dotfiles", from: "Repository"
    click_on "Refresh"
    expect(page).to have_button("Refreshing…", disabled: true)
    expect(page).to have_css("#repositories_frame turbo-cable-stream-source[connected]", visible: :all)
    Integrations::GithubApp.record_installations!(GithubAppSupport.results("jane-doe" => [ "User", %w[jane-doe/dotfiles jane-doe/new-game] ], "new-org" => [ "Organization", %w[new-org/app] ]).first["installations"])
    Run.find_by!(job_type: "repository_read").finish!("succeeded", from: "queued")
    expect(page).to have_no_button("Refreshing…", disabled: :all)
    expect(find_field("Repository").all("option").map(&:text)).to eq([ "Choose a repository", *%w[jane-doe/dotfiles jane-doe/new-game] ])
    expect([ find_field("Account").value, find_field("Repository").value, find_field("Labels").value, find_field("Runners").value ]).to eq(%w[jane-doe jane-doe/dotfiles deploy 3])
    expect(find_field("Account").all("option").map(&:text)).to eq([ "jane-doe · User", "new-org · Organization" ])
    expect(accessibility_problems).to eq([])
  end

  it "keeps an organization that a refresh no longer finds chosen, saying so, and opens nothing for another" do
    github_app!(actor: operator, accounts: { "alpha-org" => [ "Organization", %w[alpha-org/app] ], "zeta-org" => [ "Organization", %w[zeta-org/app] ] })
    install!
    fill_in "Labels", with: "deploy"
    click_on "Refresh" # beside the account, so there for a whole organization too
    expect(page).to have_css("#repositories_frame turbo-cable-stream-source[connected]", visible: :all)
    select "zeta-org · Organization", from: "Account"
    choose "The whole organization", allow_label_click: true
    Integrations::GithubApp.record_installations!(GithubAppSupport.results("alpha-org" => [ "Organization", %w[alpha-org/app] ]).first["installations"])
    Run.find_by!(job_type: "repository_read").finish!("succeeded", from: "queued")
    expect(page).to have_no_button("Refreshing…", disabled: :all)
    expect(page).to have_select("Account", selected: "zeta-org · not found", options: [ "alpha-org · Organization", "zeta-org · not found" ])
    expect(page).to have_checked_field("The whole organization").and have_text("Any of zeta-org's repositories can use it.")
    find("#service_dialog").click_button("Install")
    expect(page).to have_css("#service_dialog [role=alert]", text: "isn't installed on zeta-org")
    expect(page).to have_select("Account", selected: "zeta-org · not found")
    expect(ChangeRequest.count).to eq(0)
    select "alpha-org · Organization", from: "Account"
    expect(page).to have_text("Any of alpha-org's repositories can use it.")
  end

  it "keeps a renamed repository chosen on Change registration until another is" do
    services!(github_runner: { "target" => "repo:jane-doe/old-name", "runners" => 1, "labels" => %w[deploy], "user" => "runner" })
    visit instance_path(vm, tab: "github_runner", edit: "github_runner")
    expect(repositories).to eq([ "Choose a repository", "jane-doe/old-name · not found", "jane-doe/dotfiles", "jane-doe/side-project" ])
    expect(find_field("Repository").value).to eq("jane-doe/old-name")
    expect(page).to have_no_text("re-registers")
    select "jane-doe/side-project", from: "Repository"
    expect(page).to have_text("Each runner re-registers after its running job.")
  end

  it "says what a changed registration does to the runners" do
    services!(github_runner: { "target" => "org:example-org", "runners" => 1, "labels" => %w[deploy], "user" => "runner" })
    visit instance_path(vm, tab: "github_runner", edit: "github_runner")
    choose "One repository", allow_label_click: true
    expect(repositories.first).to eq("Choose a repository")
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

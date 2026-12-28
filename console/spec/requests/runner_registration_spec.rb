require "rails_helper"

# Installing the GitHub runner, changing its registration and removing it (RUNNER-REGISTRATION-SCOPE, FR-4.1, FR-4.2;
# mockups services-v3-runner-install.html, services-v3-runner-change.html, services-v3-runner-remove.html): one target,
# an organization or one repository, from what the GitHub integration's last passing test found; a count of runners with
# shared labels; the runners' user, fixed after install. Each opens a change of the services file. Generic names only.
RSpec.describe "GitHub runner registration", :signed_in, type: :request do
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let!(:tenant) { new_tenant!("runner", posture: "public", state: "ready", interface_identifier: "opt9", root_written: true) }
  let!(:vm) { Instance.create!(tenant: "runner", name: "runner", address: "module.runner", in_git: true, in_state: true, power_state: "on", family: "debian13") }
  let(:installed) { { "target" => "org:example-org", "runners" => 3, "labels" => %w[deploy], "user" => "runner" } }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
    Integration.transaction do
      Integration.for("vm_access").change!(settings: { user: "admin" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator)
    end
  end

  def page = Nokogiri::HTML(response.body)

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def record(services) = InstanceService.create!(tenant: "runner", name: "runner", state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)

  def dialog = page.at_css("dialog#service_dialog")

  def form(account: "example-org", scope: "org", repository: "", runners: "3", labels: "deploy", user: nil)
    { target: { account:, scope:, repository: }, runners:, labels:, user: }.compact
  end

  def install(**) = post install_service_instance_path(vm), params: { services_request: { service: "github_runner", inputs: { github_runner: form(**) } } }

  def edit(**) = post edit_service_instance_path(vm), params: { services_request: { service: "github_runner", inputs: { github_runner: form(**) } } }

  def refusal = dialog.at_css("[role=alert]").text.squish

  it "isn't offered without a passing GitHub integration, the card and the dialog linking to it" do
    record({})
    get instance_path(vm, tab: "services", category: "ci")
    dump("runner-not-offered")
    card = page.at_css("#service_github_runner")
    expect(card.at_css(".stt").text).to start_with("Not offered")
    expect(card.at_css(".stt small").text).to eq("Set up the GitHub integration first")
    expect(card.at_css(".stt a")["href"]).to eq(edit_integration_path("github_app"))
    expect(card.at_css("#install_github_runner")).to be_nil
    get instance_path(vm, tab: "services", install: "github_runner")
    expect(dialog.at_css(".svc-callout").text).to eq("Set up the GitHub integration first.")
    expect(dialog.at_css("#runner_account")).to be_nil
    expect(dialog.at_css("button[type=submit]")["disabled"]).to eq("disabled")
    install
    expect(refusal).to include("Set up the GitHub integration in Settings, Integrations first.")

    github_app!(actor: operator)
    Integration.for("github_app").update_columns(last_check_state: "failed")
    get instance_path(vm, tab: "services", category: "ci")
    expect(page.at_css("#service_github_runner .stt").text).to start_with("Not offered")
  end

  it "installs to the whole organization, a count of runners with shared labels and the runners' user" do
    github_app!(actor: operator)
    record({})
    get instance_path(vm, tab: "services", install: "github_runner")
    dump("runner-install")
    expect(dialog.at_css("#service_dialog_title").text).to eq("Install GitHub Actions runner on runner")
    expect(dialog.css("#runner_account option").map { [ _1.text, _1["value"] ] }).to eq([ [ "example-org · Organization", "example-org" ], [ "jane-doe · User", "jane-doe" ] ])
    expect(dialog.at_css("#repositories_read").text.squish).to eq("As of today #{Integration.for('github_app').last_checked_at.utc.strftime('%H:%M UTC')}. Refresh")
    expect(dialog.at_css("#runner_scope_org")["checked"]).to eq("checked")
    expect(dialog.at_css("[data-runner-target-target=orgWords]").text).to eq("Any of example-org's repositories can use it.")
    expect(dialog.at_css("[data-runner-target-target=repositoryField]").key?("hidden")).to be(true)
    expect(dialog.css("#runner_repository option").map { _1["value"] }).to eq([ "", *%w[example-org/api example-org/infra example-org/web-app jane-doe/dotfiles jane-doe/side-project] ])
    expect(dialog.css("#runner_repository option[selected]")).to be_empty # the person chooses it
    expect(dialog.at_css("#runner_runners")).to have_attributes(attributes: include("value" => have_attributes(value: "1"), "max" => have_attributes(value: "20")))
    expect([ dialog.at_css("#runner_labels_hint").text, dialog.at_css("#runner_user")["value"], dialog.at_css("#runner_user_hint").text ])
      .to eq([ "Added to self-hosted, Linux, X64", "runner", "Fixed after install" ])
    expect(dialog.at_css(".svc-df .l").text).to eq("Needs approval")
    expect(dialog.text).not_to include("token", "VM", "Permission")

    install
    change = ChangeRequest.last
    expect(response).to redirect_to(change_request_path(change))
    expect(change).to have_attributes(title: "Install GitHub Actions runner on runner in runner", kind: "services")
    expect(change.files.sole.dig("services", "services")).to eq("github_runner" => installed)
    expect(change.runner_before).to be_nil
    expect(change.runner_change?).to be(true)
    expect(change.removes_runner?).to be(false)
    change.update!(state: "rejected")

    install(user: "")
    expect(ChangeRequest.last.files.sole.dig("services", "services", "github_runner", "user")).to eq("runner") # its default
    ChangeRequest.last.update!(state: "rejected")
    install(user: "ci")
    expect(ChangeRequest.last.files.sole.dig("services", "services", "github_runner", "user")).to eq("ci")
  end

  it "installs to one repository, a user account offering one repository only, and refuses what the last test didn't find" do
    github_app!(actor: operator)
    record({})
    install(account: "jane-doe", scope: "repo", repository: "jane-doe/side-project", runners: "1")
    expect(ChangeRequest.last.files.sole.dig("services", "services", "github_runner")).to eq(installed.merge("target" => "repo:jane-doe/side-project", "runners" => 1))
    ChangeRequest.last.update!(state: "rejected")

    {
      form(account: "jane-doe", scope: "org") => "jane-doe is a user account: register its runners to one repository.",
      form(account: "other-org") => "The GitHub App isn't installed on other-org: install it there on GitHub, then refresh the list.",
      form(scope: "repo", repository: "example-org/secret") => "The GitHub App can't see example-org/secret: give it access on GitHub, then refresh the list.",
      form(scope: "repo", repository: "") => "Choose a repository.",
      form(account: "jane-doe", scope: "repo", repository: "example-org/api") => "example-org/api isn't one of jane-doe's repositories: choose one of its own.",
      form(scope: "repo", repository: "///") => "/// isn't one of example-org's repositories: choose one of its own.",
      form(account: "", scope: "repo", repository: "example-org/api") => "example-org/api isn't one of that account's repositories: choose one of its own.",
      form(runners: "21") => "Github_runner.runners isn't a valid count",
      form(runners: "") => "Github_runner.runners is required",
      form(user: "root") => "Github_runner.user isn't a valid unix_user",
      form(user: "postgres") => "Github_runner.user isn't a valid unix_user",
      form(user: "admin") => "admin is the instances' admin user: choose another user.",
      form(labels: "Deploy") => "Github_runner.labels isn't a valid labels"
    }.each do |typed, message|
      post install_service_instance_path(vm), params: { services_request: { service: "github_runner", inputs: { github_runner: typed } } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(refusal).to include(message), typed.inspect
    end
    # An account that is gone meanwhile stays chosen, never another in its place.
    install(account: "zeta-org")
    expect(refusal).to include("isn't installed on zeta-org")
    expect([ dialog.at_css("#runner_account option[selected]").text, dialog.at_css("#runner_scope_org")["checked"] ]).to eq([ "zeta-org · not found", "checked" ])
    # Refused, the dialog shows what was typed.
    post install_service_instance_path(vm), params: { services_request: { service: "github_runner", inputs: { github_runner: form(account: "jane-doe", scope: "org", runners: "2") } } }
    dump("runner-install-user-account")
    expect(dialog.at_css("#runner_account option[selected]")["value"]).to eq("jane-doe")
    expect(dialog.at_css("[data-runner-target-target=org]").key?("hidden")).to be(true)
    expect(dialog.at_css("#runner_runners")["value"]).to eq("2")
    expect(ChangeRequest.where.not(state: "rejected")).to be_empty
  end

  it "changes the target or the count, keeping the user, and records what main had for the apply's removal tokens" do
    github_app!(actor: operator)
    record("github_runner" => installed)
    get instance_path(vm, tab: "github_runner", edit: "github_runner")
    dump("runner-change")
    expect(dialog.at_css("#service_dialog_title").text).to eq("Change runner's registration")
    expect(dialog.at_css("form")["data-runner-target-target-value"]).to eq("org:example-org")
    expect(dialog.at_css("form")["data-runner-target-count-value"]).to eq("3")
    expect(dialog.at_css("form")["data-runner-target-labels-value"]).to eq("deploy")
    expect(dialog.at_css("#runner_runners")["value"]).to eq("3")
    expect(dialog.at_css("#runner_labels")["value"]).to eq("deploy")
    expect(dialog.at_css("#runner_user")).to be_nil # fixed after install
    expect(dialog.at_css("[data-runner-target-target=words]")).to be_present

    edit(scope: "repo", repository: "example-org/web-app")
    change = ChangeRequest.last
    expect(change.title).to eq("Change GitHub Actions runner's settings on runner in runner")
    expect(change.files.sole["services"]).to include("services" => { "github_runner" => installed.merge("target" => "repo:example-org/web-app") }, "runner_before" => installed,
                                                     "runner_change" => true)
    expect(change.runner_before).to eq(installed)
    change.update!(state: "rejected")

    edit(runners: "2")
    expect(ChangeRequest.last.files.sole.dig("services", "services", "github_runner")).to eq(installed.merge("runners" => 2))
    ChangeRequest.last.update!(state: "rejected")

    edit(user: "ci")
    expect(refusal).to include("User is fixed after install: remove GitHub Actions runner and install it again to change it.")
    edit
    expect(refusal).to include("These are the services main has already: nothing to change.")
    # A target the last test no longer finds is refused only when it changes.
    github_app!(actor: operator, accounts: { "jane-doe" => [ "User", %w[jane-doe/side-project] ] })
    edit(runners: "4")
    expect(ChangeRequest.last.files.sole.dig("services", "services", "github_runner", "runners")).to eq(4)
  end

  it "keeps a repository that was renamed since chosen, beside its new name, and an account that is gone" do
    github_app!(actor: operator)
    record("github_runner" => installed.merge("target" => "repo:jane-doe/old-name"))
    show = -> { get instance_path(vm, tab: "github_runner", edit: "github_runner") }
    show.()
    dump("runner-renamed")
    expect(dialog.at_css("#runner_repository option[selected]").then { [ _1.text, _1["value"] ] }).to eq([ "jane-doe/old-name · not found", "jane-doe/old-name" ])
    edit(account: "jane-doe", scope: "repo", repository: "jane-doe/old-name", runners: "4")
    expect(ChangeRequest.last.files.sole.dig("services", "services", "github_runner")).to include("target" => "repo:jane-doe/old-name", "runners" => 4)
    ChangeRequest.last.update!(state: "rejected")
    edit(account: "jane-doe", scope: "repo", repository: "")
    expect(refusal).to eq("Nothing was opened. Choose a repository.")
    expect([ dialog.at_css("#runner_account option[selected]")["value"], dialog.at_css("#runner_scope_repo")["checked"] ]).to eq(%w[jane-doe checked])

    InstanceService.update_all(services: { "github_runner" => installed.merge("target" => "org:gone-org") })
    show.()
    expect(dialog.at_css("#runner_account option[selected]").then { [ _1.text, _1["value"] ] }).to eq([ "gone-org · not found", "gone-org" ])
    expect(dialog.at_css("#runner_scope_org")["checked"]).to eq("checked")
    expect(dialog.at_css("span:has(> [data-runner-target-target=access])").key?("hidden")).to be(true)
  end

  it "refreshes the repositories in the dialog, says so when that failed, and links to where the app gets access" do
    github_app!(actor: operator, at: 2.days.ago)
    Integration.for("github_app").update_columns(credential_set_at: 3.days.ago)
    record({})
    dialog_path = instance_path(vm, tab: "services", install: "github_runner")
    get dialog_path
    expect(page.at_css("#repositories_frame")["data-src"]).to eq(dialog_path)
    expect(dialog.at_css("[data-runner-target-target=access]")["href"]).to eq("https://github.com/organizations/example-org/settings/installations/5001")
    expect(JSON.parse(dialog.at_css("[data-accounts]")["data-accounts"]).last).to eq("login" => "jane-doe", "label" => "jane-doe · User", "org" => false, "access" => "https://github.com/settings/installations/5002",
                                                                                    "repositories" => [ %w[jane-doe/dotfiles jane-doe/dotfiles], %w[jane-doe/side-project jane-doe/side-project] ])
    2.times { post refresh_repositories_instance_path(vm) }
    expect(response).to redirect_to(dialog_path)
    run = Run.find_by!(job_type: "repository_read")
    expect(run).to have_attributes(state: "queued", started_by_id: operator.id)
    get dialog_path
    expect(dialog.at_css("#repositories_read button").then { [ _1.text, _1.key?("disabled") ] }).to eq([ "Refreshing…", true ])
    expect(dialog.at_css("#repositories_frame turbo-cable-stream-source")["signed-stream-name"]).to eq(Turbo::StreamsChannel.signed_stream_name([ run, :state ]))
    expect(Run::PARTS["repository_read"]).to eq([ dialog.at_css("turbo-frame:has([data-accounts])")["id"] ])
    run.update_columns(state: "failed", failure_reason: "error")
    get dialog_path
    expect(dialog.at_css("#repositories_unread").text).to start_with("The last refresh failed: ")

    post refresh_repositories_instance_path(vm), params: { edit: "1" }
    expect(response).to redirect_to(instance_path(vm, tab: "github_runner", edit: "github_runner"))
    Integration.for("github_app").update_columns(last_check_state: "failed")
    Run.delete_all
    expect { post refresh_repositories_instance_path(vm) }.not_to change(Run, :count)
  end

  it "removes every runner without asking for the instance's name, the change recording the runner's uninstall" do
    record("docker" => {}, "github_runner" => installed)
    get instance_path(vm, tab: "github_runner", remove: "github_runner")
    dump("runner-remove")
    expect(dialog.at_css("#service_dialog_title").text).to eq("Remove GitHub Actions runner from runner?")
    expect(dialog.at_css(".svc-db").text.squish).to eq("Each of the 3 runners is deregistered from GitHub after its running job, then removed.")
    expect(dialog.at_css("#confirm_remove")).to be_nil
    expect(dialog.at_css(".svc-df").text.squish).to eq("Needs approval Cancel Remove")
    post remove_service_instance_path(vm), params: { services_request: { service: "github_runner" } }
    change = ChangeRequest.last
    expect(change.files.sole["services"]).to include("services" => { "docker" => {} }, "uninstall" => [ "github_runner" ], "runner_before" => installed, "runner_change" => true)
    expect(change).to have_attributes(removes_runner?: true, removes_agent?: false, runner_before: installed)

    # A change of another service on a runner's instance doesn't touch the runner: its apply mints no token.
    change.update!(state: "rejected")
    post remove_service_instance_path(vm), params: { services_request: { service: "docker" } }
    expect(ChangeRequest.last.files.sole["services"].keys).not_to include("runner_change", "runner_before")
    expect(ChangeRequest.last).to have_attributes(runner_change?: false, runner_before: nil)
    ChangeRequest.last.update!(state: "rejected")

    InstanceService.update_all(services: { "github_runner" => installed.merge("runners" => 1) })
    get instance_path(vm, tab: "github_runner", remove: "github_runner")
    expect(dialog.at_css(".svc-db").text.squish).to eq("The runner is deregistered from GitHub after its running job, then removed.")
  end
end

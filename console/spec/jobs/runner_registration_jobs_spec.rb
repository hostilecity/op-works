require "rails_helper"

# The GitHub runner's registration at apply (RUNNER-REGISTRATION-SCOPE, FR-4.1; ADR 0003 as amended), against stand-ins
# for git and Ansible and GitHub's API, stubbed. The worker mints a registration token for each of the count's runners
# and a removal token for each runner of the target being replaced, with installation tokens narrowed to the target,
# and gives them to the play's environment alone; a Remove plays github_runner_remove.yml before the services; once
# applied, any runner of the install's names left where it no longer belongs is deleted. Nothing keeps a token.
RSpec.describe "The GitHub runner's registration at apply" do
  include_context "terraform stand-ins"

  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:github) { "https://api.github.com" }
  let(:host_name) { "stg-shadetree-vm.hostilecity.net" }
  let(:org) { { "target" => "org:example-org", "runners" => 2, "labels" => %w[deploy], "user" => "runner" } }
  let(:repo) { { "target" => "repo:jane-doe/side-project", "runners" => 1, "labels" => %w[deploy], "user" => "runner" } }
  let!(:instance) { Instance.create!(tenant: "legacy/shadetree", name: "stg-shadetree", address: "module.stg-shadetree", in_git: true, in_state: true) }
  let!(:checks) { stub_ci(ci_passed) }

  def fingerprint(content) = Runs::ServicesPlan.for(content, File.read(fake.join("head")).strip, nil).fingerprint

  def json(body, status: 200) = { status:, body: body.to_json, headers: { "Content-Type" => "application/json" } }

  def file(services) = Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services:, catalog:)

  def main_has(content)
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/shadetree"))
    fake.join("files", file({}).path).write(content)
  end

  def playbooks = tool_calls("ansible-playbook").map { _1["args"].first }

  def runner_env(call) = call["env"].select { |name, _| name.start_with?("OP_WORKS_RUNNER_") }

  # An approved services change of stg-shadetree's file, its apply run done.
  def apply!(services, before: nil, uninstall: nil, runner_change: true, main: nil)
    content = file(services).content
    main_has(content)
    values = { "name" => "stg-shadetree", "services" => services, "uninstall" => uninstall, "runner_before" => before, "runner_change" => (true if runner_change), "main" => main }.compact
    change = ChangeRequest.create!(root: "legacy/shadetree", title: "Services on stg-shadetree", kind: "services", state: "waiting_for_approval", plan_hash: fingerprint(content),
                                   head_sha: "b" * 40, base_sha: main_sha, pr_number: 42, branch: "console/change-1", files: [ { "services" => values } ],
                                   **ChangeRequest.requested_by(operator))
    change.approve!(actor: operator, plan_hash: change.plan_hash)
    Runs::ServiceApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  # The app's installation on a target, a token narrowed for runners, and the runner tokens minted with it, numbered.
  def target!(path, permissions, repositories: nil, prefix:)
    stub_request(:get, "#{github}#{path}/installation").to_return(json({ id: 77 }))
    stub_request(:post, "#{github}/app/installations/77/access_tokens").with(body: { permissions:, repositories: }.compact.to_json)
                                                                     .to_return(json({ token: "ghs_#{prefix}#{'i' * 30}" }, status: 201))
    %w[registration remove].each do |kind|
      tokens = (1..4).map { json({ token: "#{prefix.upcase}#{kind.upcase}TOKEN#{_1}" }, status: 201) }
      stub_request(:post, "#{github}#{path}/actions/runners/#{kind == 'remove' ? 'remove-token' : 'registration-token'}").with(headers: { "Authorization" => "Bearer ghs_#{prefix}#{'i' * 30}" })
                                                                                                                  .to_return(*tokens)
    end
  end

  def org! = target!("/orgs/example-org", { organization_self_hosted_runners: "write" }, prefix: "org")

  def repo! = target!("/repos/jane-doe/side-project", { administration: "write" }, repositories: [ "side-project" ], prefix: "repo")

  def runners!(path, names) = stub_request(:get, "#{github}#{path}/actions/runners?per_page=100&page=1").to_return(json({ runners: names.each_with_index.map { { id: _2 + 1, name: _1 } } }))

  before do
    StoredCatalog.record!(catalog:, commit_sha: main_sha)
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: ssh_key, actor: operator) }
    github_app!(actor: operator, repository: "hostilecity/op-works")
    FileUtils.mkdir_p(fake.join("files/ansible"))
    answer("inventory.json", { "_meta" => { "hostvars" => { host_name => { "instance_tenant" => "legacy/shadetree", "instance_name" => "stg-shadetree" } } } }.to_json)
    answer("recap", "#{host_name} : ok=9 changed=0 unreachable=0 failed=0 skipped=0")
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    { "ansible-inventory" => %(cat "#{fake}/inventory.json"),
      "ansible-playbook" => %(echo "PLAY RECAP ****"; if [ "$1" = playbook.yml ] && [ -f "#{fake}/recap_main" ]; then cat "#{fake}/recap_main"; else cat "#{fake}/recap"; fi; echo) }.each do |tool, body|
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    [ Runs::ServiceProposeJob, Runs::ServiceApplyJob ].each do |job|
      stub_const("#{job}::WORKSPACES", -> { workspaces })
      stub_const("#{job}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    end
    stub_request(:put, "#{github}/repos/hostilecity/op-works/pulls/42/merge").to_return(json({ merged: true, sha: "c" * 40 }))
    answer("head", "c" * 40) # main after the merge
  end

  it "registers an organization's runners with a token each, through the environment alone, and keeps none" do
    org!
    change = apply!({ "github_runner" => org })
    expect(change.state).to eq("applied")
    play = tool_calls("ansible-playbook").sole
    expect(play["args"].first).to eq("playbook.yml")
    # An install: registration tokens only, as nothing is replaced.
    expect(runner_env(play)).to eq("OP_WORKS_RUNNER_REGISTRATION_TOKEN_1" => "ORGREGISTRATIONTOKEN1", "OP_WORKS_RUNNER_REGISTRATION_TOKEN_2" => "ORGREGISTRATIONTOKEN2")
    expect(play["args"].join(" ")).not_to include("TOKEN") # never on a command line
    log = lines(change.apply_run).join("\n")
    expect(log).to include("Minting 2 registration tokens for example-org.")
    expect(log).not_to include("removal tokens")
    expect(log).not_to include("ORGREGISTRATIONTOKEN", "ORGREMOVETOKEN", "ghs_org")
    expect(change.attributes.to_json + change.apply_run.attributes.to_json + AuditEvent.all.to_json + RunLogLine.all.to_json).not_to include("TOKEN1", "ghs_")
    expect(a_request(:get, %r{/actions/runners\?})).not_to have_been_made # nothing replaced: nothing to sweep
  end

  it "re-registers to a new target with removal tokens for the old one, then deletes any old registration left behind" do
    repo!
    org!
    runners!("/orgs/example-org", %w[stg-shadetree-1 stg-shadetree-2 other-1])
    deleted = [ stub_request(:delete, "#{github}/orgs/example-org/actions/runners/1").to_return(status: 204), stub_request(:delete, "#{github}/orgs/example-org/actions/runners/2").to_return(status: 204) ]
    change = apply!({ "github_runner" => repo }, before: org)
    expect(change.state).to eq("applied")
    expect(runner_env(tool_calls("ansible-playbook").sole)).to eq("OP_WORKS_RUNNER_REGISTRATION_TOKEN_1" => "REPOREGISTRATIONTOKEN1",
                                                                  "OP_WORKS_RUNNER_REMOVAL_TOKEN_1" => "ORGREMOVETOKEN1", "OP_WORKS_RUNNER_REMOVAL_TOKEN_2" => "ORGREMOVETOKEN2")
    deleted.each { expect(_1).to have_been_requested.once }
    expect(a_request(:delete, "#{github}/orgs/example-org/actions/runners/3")).not_to have_been_made
    expect(lines(change.apply_run)).to include("Deleted stg-shadetree-1 and stg-shadetree-2 from example-org: their removal didn't reach GitHub.")
  end

  it "removes the highest-numbered runners for a smaller count on the same target, and sweeps only those" do
    org!
    runners!("/orgs/example-org", %w[stg-shadetree-1 stg-shadetree-2])
    stub_request(:delete, "#{github}/orgs/example-org/actions/runners/2").to_return(status: 204)
    change = apply!({ "github_runner" => org.merge("runners" => 1) }, before: org)
    expect(runner_env(tool_calls("ansible-playbook").sole).keys).to eq(%w[OP_WORKS_RUNNER_REGISTRATION_TOKEN_1 OP_WORKS_RUNNER_REMOVAL_TOKEN_1 OP_WORKS_RUNNER_REMOVAL_TOKEN_2])
    expect(lines(change.apply_run)).to include("Deleted stg-shadetree-2 from example-org: their removal didn't reach GitHub.")
    change.update_columns(state: "rejected")
    FileUtils.rm_f(fake.join("calls"))

    runners!("/orgs/example-org", %w[stg-shadetree-1])
    change = apply!({ "github_runner" => org.merge("labels" => %w[ci]) }, before: org)
    expect(lines(change.apply_run)).not_to include(start_with("Deleted")) # the same names on the same target: none left behind
    change.update_columns(state: "rejected")
    change = apply!({ "github_runner" => org.merge("runners" => 1) }, before: org.merge("runners" => 1, "labels" => %w[ci]))
    expect(a_request(:get, "#{github}/orgs/example-org/actions/runners?per_page=100&page=1")).to have_been_made.once
    expect(change.state).to eq("applied")
  end

  it "deregisters every runner on Remove before the services, with removal tokens for the last applied target" do
    org!
    runners!("/orgs/example-org", [])
    change = apply!({ "docker" => {} }, before: org, uninstall: [ "github_runner" ])
    expect(change).to have_attributes(state: "applied", removes_runner?: true)
    expect(playbooks).to eq(%w[github_runner_remove.yml playbook.yml])
    expect(tool_calls("ansible-playbook").map { runner_env(_1) }).to all(eq("OP_WORKS_RUNNER_REMOVAL_TOKEN_1" => "ORGREMOVETOKEN1", "OP_WORKS_RUNNER_REMOVAL_TOKEN_2" => "ORGREMOVETOKEN2"))
    expect(lines(change.apply_run)).to include("No runner of stg-shadetree's is left on example-org.")

    change.update_columns(state: "rejected")
    FileUtils.rm_f(fake.join("calls"))
    answer("recap", "")
    change = apply!({ "docker" => {} }, before: org, uninstall: [ "github_runner" ])
    expect(change.failure).to eq("Ansible didn't remove the GitHub runner from stg-shadetree (no recap): nothing else was applied")
    expect(playbooks).to eq(%w[github_runner_remove.yml])
    answer("recap", "#{host_name} : ok=1 changed=0 unreachable=0 failed=1 skipped=0")
    change.update_columns(state: "rejected")
    expect(apply!({ "docker" => {} }, before: org, uninstall: [ "github_runner" ]).failure).to end_with("(0 unreachable, 1 failed): nothing else was applied")
  end

  it "records the runner's removal, then the services (CHANGE-STEPS)", :records_steps do
    org!
    runners!("/orgs/example-org", [])
    expect(steps_of(apply!({ "docker" => {} }, before: org, uninstall: [ "github_runner" ]))).to eq([ "final_checks done", "remove_runner done", "update_services done" ])
  end

  it "doesn't sweep after a play that never got into the instance: its runners are as they were" do
    org!
    runners!("/orgs/example-org", %w[stg-shadetree-1])
    delete = stub_request(:delete, %r{/orgs/example-org/actions/runners/})
    answer("recap", "#{host_name} : ok=0 changed=0 unreachable=1 failed=0 skipped=0")
    change = apply!({ "docker" => {} }, before: org, uninstall: [ "github_runner" ])
    expect(change).to have_attributes(state: "failed", failure: start_with("Can't reach stg-shadetree"), untouched?: true)
    expect(delete).not_to have_been_requested

    # Removed, and only then can the instance not be reached: what GitHub still lists is swept.
    change.update_columns(state: "rejected")
    gone = stub_request(:delete, "#{github}/orgs/example-org/actions/runners/1").to_return(status: 204)
    answer("recap_main", File.read(fake.join("recap")))
    answer("recap", "#{host_name} : ok=9 changed=2 unreachable=0 failed=0 skipped=0")
    change = apply!({ "docker" => {} }, before: org, uninstall: [ "github_runner" ])
    expect(change).to have_attributes(state: "failed", failure: start_with("Can't reach stg-shadetree"), untouched?: false)
    expect(gone).to have_been_requested
  end

  it "sweeps after a play stopped at the time limit: it may have moved the runners" do
    repo!
    org!
    runners!("/orgs/example-org", %w[stg-shadetree-1])
    gone = stub_request(:delete, "#{github}/orgs/example-org/actions/runners/1").to_return(status: 204)
    stub_const("Runs::ServiceApplyJob::ANSIBLE_TIMEOUT", 1.second)
    fake.join("ansible-playbook").write("#!/bin/sh\nexec sleep 30\n")
    change = apply!({ "github_runner" => repo }, before: org)
    expect(change).to have_attributes(state: "failed", untouched?: false)
    expect(change.apply_run.state).to eq("failed")
    expect(gone).to have_been_requested.once
  end

  it "sweeps once the role has run, finished or not, leaving a runner GitHub won't delete while it runs a job, and only logs a sweep GitHub refuses" do
    repo!
    org!
    runners!("/orgs/example-org", %w[stg-shadetree-1 stg-shadetree-2])
    stub_request(:delete, "#{github}/orgs/example-org/actions/runners/1").to_return(status: 204)
    stub_request(:delete, "#{github}/orgs/example-org/actions/runners/2").to_return(json({ message: "Runner is still running a job" }, status: 422))
    answer("recap_main", "#{host_name} : ok=1 changed=0 unreachable=0 failed=1 skipped=0")
    change = apply!({ "github_runner" => repo }, before: org)
    expect(change.state).to eq("failed")
    expect(lines(change.apply_run)).to include("Deleted stg-shadetree-1 from example-org: their removal didn't reach GitHub.") # no orphan on the old target
    FileUtils.rm_f(fake.join("recap_main"))
    change.update_columns(state: "rejected")
    stub_request(:get, "#{github}/orgs/example-org/actions/runners?per_page=100&page=1").to_return(json({ message: "Forbidden" }, status: 403))
    change = apply!({ "github_runner" => repo }, before: org)
    expect(change.state).to eq("applied")
    expect(lines(change.apply_run)).to include("Couldn't check example-org for runners left behind: GitHub wouldn't list example-org's runners (HTTP 403: Forbidden)")
  end

  it "refuses to apply the runner without the GitHub integration, or when GitHub won't mint a token, saying why" do
    Integration.for("github_app").destroy!
    change = apply!({ "github_runner" => org }, before: org.merge("runners" => 1))
    expect(change.failure).to eq("GitHub is not set up in Settings, Integrations")
    expect(fake.join("calls")).not_to exist # not even a clone
    expect(a_request(:any, %r{api.github.com/(app|orgs)/})).not_to have_been_made # the role didn't run: nothing to sweep

    change.update_columns(state: "rejected")
    github_app!(actor: operator, repository: "hostilecity/op-works").update_columns(credential_box: Integration.for("vm_access").credential_box)
    expect(apply!({ "github_runner" => org }).failure).to eq("a saved credential can't be opened by this worker: test the integrations in Settings")

    ChangeRequest.update_all(state: "rejected")
    github_app!(actor: operator, repository: "hostilecity/op-works")
    allow(Integrations::GithubApp).to receive(:new).and_raise(Runs::Failure.new("error", "the GitHub App's private key can't be read: save it again in Settings, Integrations"))
    expect(apply!({ "github_runner" => org }).failure).to eq("the GitHub App's private key can't be read: save it again in Settings, Integrations")
    allow(Integrations::GithubApp).to receive(:new).and_call_original

    ChangeRequest.update_all(state: "rejected")
    stub_request(:get, "#{github}/orgs/example-org/installation").to_return(json({ message: "Not Found" }, status: 404))
    expect(apply!({ "github_runner" => org }).failure).to eq("GitHub wouldn't find the GitHub App's installation on example-org (HTTP 404: Not Found)")

    ChangeRequest.update_all(state: "rejected")
    expect(apply!({ "docker" => {} }).state).to eq("applied") # a file without the runner asks nothing of its target
  end

  it "reads the runner's inputs from a services file, and none from one it can't read" do
    job = Runs::ServiceApplyJob.new
    expect(job.send(:runner_inputs, file({ "github_runner" => org }).content)).to eq(org)
    expect(job.send(:runner_inputs, file({ "docker" => {} }).content)).to be_nil
    expect(job.send(:runner_inputs, "- [not yaml")).to be_nil
    expect(job.send(:runner_inputs, "- a list")).to be_nil
    expect(job.send(:runner_inputs, "github_runner: text")).to be_nil
  end

  it "mints registration tokens best effort for any apply that lists the runner, removal tokens only for a change of it or Check and approve" do
    org!
    change = apply!({ "docker" => {}, "github_runner" => org }, runner_change: false)
    expect(change.state).to eq("applied")
    expect(runner_env(tool_calls("ansible-playbook").sole).keys).to eq(%w[OP_WORKS_RUNNER_REGISTRATION_TOKEN_1 OP_WORKS_RUNNER_REGISTRATION_TOKEN_2])
    expect(lines(change.apply_run).join).not_to include("removal tokens")

    change.update_columns(state: "rejected")
    FileUtils.rm_f(fake.join("calls"))
    stub_request(:get, "#{github}/orgs/example-org/installation").to_return(json({ message: "Not Found" }, status: 404))
    change = apply!({ "docker" => {}, "github_runner" => org }, runner_change: false)
    expect(change.state).to eq("applied") # best effort: the role fails only if a runner needs registering
    expect(runner_env(tool_calls("ansible-playbook").sole)).to be_empty
    expect(lines(change.apply_run)).to include("No registration tokens for example-org: GitHub wouldn't find the GitHub App's installation on example-org (HTTP 404: Not Found). " \
                                               "A runner this apply would register fails the play before anything changes.")
    change.update_columns(state: "rejected")
    expect(apply!({ "github_runner" => org }).failure).to eq("GitHub wouldn't find the GitHub App's installation on example-org (HTTP 404: Not Found)") # required for a change of it
    ChangeRequest.update_all(state: "rejected")
    FileUtils.rm_f(fake.join("calls"))
    WebMock.reset!
    stub_infrastructure_tokens
    stub_ci(ci_passed)
    stub_request(:put, "#{github}/repos/hostilecity/op-works/pulls/42/merge").to_return(json({ merged: true, sha: "c" * 40 }))
    org!
    apply!({ "github_runner" => org }, runner_change: false, main: true)
    expect(runner_env(tool_calls("ansible-playbook").sole).keys).to eq(%w[OP_WORKS_RUNNER_REGISTRATION_TOKEN_1 OP_WORKS_RUNNER_REGISTRATION_TOKEN_2
                                                                        OP_WORKS_RUNNER_REMOVAL_TOKEN_1 OP_WORKS_RUNNER_REMOVAL_TOKEN_2])
  end

  it "removes the runner even when GitHub won't mint removal tokens, minting before any play" do
    stub_request(:get, "#{github}/orgs/example-org/installation").to_return(json({ message: "Not Found" }, status: 404))
    change = apply!({ "docker" => {} }, before: org, uninstall: [ "github_runner" ])
    expect(change.state).to eq("applied")
    expect(playbooks).to eq(%w[github_runner_remove.yml playbook.yml])
    expect(tool_calls("ansible-playbook").map { runner_env(_1) }).to all(be_empty)
    log = lines(change.apply_run)
    said = "No removal tokens for example-org: GitHub wouldn't find the GitHub App's installation on example-org (HTTP 404: Not Found). " \
           "The runners are removed from the instance all the same; any GitHub still lists is deleted after the play, or by hand in its settings (Actions, Runners)."
    expect(log).to include(said)
    expect(log.index(said)).to be < log.index { _1.include?("ansible-playbook") || _1.start_with?("PLAY RECAP") }
    expect(lines(change.apply_run)).to include(start_with("Couldn't check example-org for runners left behind"))
  end

  it "checks a Remove's deregistration too, before approval" do
    change = ChangeRequest.propose!(root: "legacy/shadetree", title: "Remove GitHub Actions runner", kind: "services", actor: operator,
                                    files: [ { "services" => { "name" => "stg-shadetree", "services" => { "docker" => {} }, "uninstall" => [ "github_runner" ], "runner_before" => org } } ])
    stub_request(:post, "#{github}/repos/hostilecity/op-works/pulls").to_return(json({ number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }, status: 201))
    run = Run.find_by!(job_type: "service_propose")
    Runs::ServiceProposeJob.perform_now(run.id)
    expect(playbooks).to eq(%w[github_runner_remove.yml playbook.yml])
    expect(tool_calls("ansible-playbook").map { _1["args"].include?("--check") }).to eq([ true, true ])
    expect(tool_calls("ansible-playbook").map { runner_env(_1) }).to all(be_empty) # a check mints no token
    expect(run.reload.summary).to eq("Ansible's check: nothing would change. The GitHub runner's removal checked: on apply, each runner is deregistered from GitHub after its running job, then removed.")
  end
end

require "rails_helper"

# Check and approve (SERVICES-CHECK-APPROVE): a services change that writes nothing. Its propose run checks main's
# services file and Ansible roles as they are, opening no pull request; its approval binds to their fingerprint; its
# apply merges nothing and runs Ansible from main only while that fingerprint holds. Against the stand-ins for git, and
# for ansible-inventory and ansible-playbook on the tool path; no VM is reached.
RSpec.describe "Check and approve" do
  include_context "terraform stand-ins"

  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:file) { Generated::ServicesFile.new(tenant: "fleet", name: "web", services: { "docker" => {} }, catalog:) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:host) { "web-vm.example.net" }
  let!(:instance) do
    new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true)
    Instance.create!(tenant: "fleet", name: "web", address: "module.web", in_git: true, in_state: true, power_state: "on", family: "debian13")
  end

  # The stand-in's git answers HEAD:ansible with HEAD's id.
  def fingerprint(content, tree: File.read(fake.join("head")).strip) = Runs::ServicesPlan.for(content, tree, nil).fingerprint

  def recap(changed: 0, unreachable: 0, failed: 0) = answer("recap", "#{host} : ok=9 changed=#{changed} unreachable=#{unreachable} failed=#{failed} skipped=0")

  def main_has(content)
    FileUtils.mkdir_p(fake.join("files/tf-config/tenants/fleet"))
    fake.join("files", file.path).write(content)
  end

  def check_and_approve = ServicesMainCheck.new(instance: instance.reload).submit!(actor: operator)

  before do
    StoredCatalog.record!(catalog:, commit_sha: main_sha)
    InstanceService.create!(tenant: "fleet", name: "web", state: "generated", services: { "docker" => {} }, commit_sha: main_sha, synced_at: Time.current)
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: ssh_key, actor: operator) }
    FileUtils.mkdir_p(fake.join("files/ansible"))
    main_has(file.content)
    answer("inventory.json", { "_meta" => { "hostvars" => { host => { "instance_tenant" => "fleet", "instance_name" => "web" } } } }.to_json)
    recap
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    { "ansible-inventory" => %(cat "#{fake}/inventory.json"),
      "ansible-playbook" => %(echo "PLAY RECAP ****"; cat "#{fake}/recap"; echo) }.each do |tool, body|
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    [ Runs::ServiceProposeJob, Runs::ServiceApplyJob ].each do |job|
      stub_const("#{job}::WORKSPACES", -> { workspaces })
      stub_const("#{job}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    end
  end

  # GitHub is never asked: no pull request is opened, no CI read and nothing merged (WebMock refuses any request).
  it "checks main as it is with no pull request, binds the approval to its fingerprint, and applies main with no merge" do
    change = check_and_approve
    expect(change).to have_attributes(kind: "services", state: "proposing", pr_number: nil, target_path: file.path, checks_main?: true,
                                      title: "Check and approve web's services in #{instance.tenant_label}")
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).last.changeset).to include("files" => [ file.path ], "services" => [ %w[docker], %w[docker] ], "check" => "main")
    propose = Run.find_by!(job_type: "service_propose")
    Runs::ServiceProposeJob.perform_now(propose.id)
    expect(propose.reload).to have_attributes(state: "succeeded", summary: "Ansible's check: nothing would change.")
    expect(change.reload).to have_attributes(state: "waiting_for_approval", plan_hash: fingerprint(file.content), head_sha: main_sha, base_sha: nil, merge_sha: nil)
    expect(tool_calls("git", "push")).to be_empty
    expect(tool_calls("ansible-playbook").sole["args"]).to include("--limit", host, "--check")
    expect(lines(propose)).to include("Ansible's check: nothing would change. Main's services file and Ansible roles, as they are now, waits for approval.")

    expect(change.approve!(actor: operator, plan_hash: "0" * 64)).to be(false) # only the check shown is approved
    recap(changed: 3)
    expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_APPROVED).last.changeset).to include("plan_hash" => change.plan_hash, "commit" => main_sha)
    apply = change.reload.apply_run
    Runs::ServiceApplyJob.perform_now(apply.id)
    expect(apply.reload).to have_attributes(state: "succeeded", summary: "Applied: 3 tasks changed.")
    expect(change.reload).to have_attributes(state: "applied", merge_sha: nil)
    expect(tool_calls("ansible-playbook").last["args"]).not_to include("--check")
    expect(Run.where(job_type: "service_check").sole.parameters).to eq("tenant" => "fleet", "instance" => "web")
  end

  it "applies nothing when main's file or roles changed after the check, and checks again for approval" do
    change = check_and_approve
    Runs::ServiceProposeJob.perform_now(Run.find_by!(job_type: "service_propose").id)
    change.reload.approve!(actor: operator, plan_hash: change.plan_hash)
    answer("head", "d" * 40) # main moved: its ansible/ tree is another
    apply = change.reload.apply_run
    Runs::ServiceApplyJob.perform_now(apply.id)
    expect(apply.reload).to have_attributes(state: "failed", failure_reason: "needs_approval")
    expect(change.reload).to have_attributes(state: "waiting_for_approval", plan_hash: fingerprint(file.content, tree: "d" * 40), head_sha: "d" * 40)
    expect(tool_calls("ansible-playbook").map { _1["args"].include?("--check") }).to eq([ true, true ]) # checked twice, never applied
  end

  it "ends the change when Ansible doesn't finish, so the Services tab offers Check and approve again" do
    change = check_and_approve
    Runs::ServiceProposeJob.perform_now(Run.find_by!(job_type: "service_propose").id)
    change.reload.approve!(actor: operator, plan_hash: change.plan_hash)
    recap(unreachable: 1)
    Runs::ServiceApplyJob.perform_now(change.reload.apply_run_id)
    expect(change.reload).to have_attributes(state: "failed", failure: "Can't reach web: check that it's on and that its address is right.", merge_sha: nil)
    expect(change.plan_again?).to be(false)
    expect(change.pending?).to be(false)
    expect(ServiceMarketplace.new(instance).check_and_approve?).to be(true)
  end

  it "waits behind the same VM's earlier services apply, as any services change does, then applies" do
    change = check_and_approve
    Runs::ServiceProposeJob.perform_now(Run.find_by!(job_type: "service_propose").id)
    earlier = Run.create!(job_type: "service_apply", parameters: { "tenant" => "fleet", "change_request" => change.id }, root: "fleet", state: "running",
                          **Run.starter_columns(operator))
    change.reload.approve!(actor: operator, plan_hash: change.plan_hash)
    apply = change.reload.apply_run
    Runs::ServiceApplyJob.perform_now(apply.id)
    expect(apply.reload).to be_parked
    expect(lines(apply)).to eq([ "Waiting for #{earlier.title}, started earlier, to end first." ])
    expect(tool_calls("ansible-playbook").count).to eq(1) # the check only

    earlier.update_columns(state: "succeeded")
    expect(until_unparked(Runs::ServiceApplyJob, apply)).to eq(0)
    expect(change.reload).to have_attributes(state: "applied", merge_sha: nil)
  end

  it "supersedes a failed check-and-approve, approved or not, when the next change of the file is made" do
    failed = check_and_approve
    Runs::ServiceProposeJob.perform_now(Run.find_by!(job_type: "service_propose").id)
    failed.reload.approve!(actor: operator, plan_hash: failed.plan_hash)
    recap(unreachable: 1)
    Runs::ServiceApplyJob.perform_now(failed.reload.apply_run_id)
    expect(failed.reload).to have_attributes(state: "failed", approved_by_label: operator.email)
    expect(ChangeRequest.checking_main).to eq([ failed ])

    later = check_and_approve
    expect(failed.reload).to have_attributes(state: "superseded", superseded_by: later)
    expect(Run.where(job_type: "pull_close")).to be_empty # no pull request to close
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_SUPERSEDED).sole.changeset).to eq("state" => %w[failed superseded], "superseded_by" => later.id)

    # The sweep too, for one a later change passed before superseding was recorded, with no open pull request to ask about.
    failed.update_columns(state: "failed", superseded_by_id: nil)
    expect(ChangeRequest.supersede_passed!(actor: Audit::SYSTEM, open: [])).to eq([ failed ])
    expect(failed.reload.state).to eq("superseded")
  end

  it "refuses while a change of the VM's services is open, with no services on main, or without VM access" do
    check_and_approve
    form = ServicesMainCheck.new(instance:)
    expect(form.submit!(actor: operator)).to be_nil
    expect(form.errors.full_messages).to eq([ "Change ##{ChangeRequest.last.id} for web's services is still open." ])
    expect(ChangeRequest.count).to eq(1)

    Runs::ServiceProposeJob.perform_now(Run.find_by!(job_type: "service_propose").id)
    expect(ChangeRequest.last.reject!(actor: operator)).to be(true) # no pull request to close
    expect(Run.where(job_type: "pull_close")).to be_empty
    InstanceService.find_by!(name: "web").update!(services: {})
    form = ServicesMainCheck.new(instance:)
    expect(form.submit!(actor: operator)).to be_nil
    expect(form.errors.full_messages).to eq([ "web has no services on main to check." ])

    InstanceService.find_by!(name: "web").update!(services: { "docker" => {} })
    Integration.for("vm_access").destroy!
    form = ServicesMainCheck.new(instance:)
    expect(form.submit!(actor: operator)).to be_nil
    expect(form.errors.full_messages).to eq([ "Set up Instance access in Settings, Integrations first." ])
  end
end

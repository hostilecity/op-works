require "rails_helper"

# Cloudflare Access on the worker (CLOUDFLARE-ACCESS-SERVICE, ADR 0025): a root with access-control files is planned with
# the lists it names as one sensitive variable and the One-time PIN login method's ID, looked up, never asked; every
# address is masked in the log; a hostname with an Access application made outside op-works is refused; an allow list's
# save plans main as it is with the new addresses, and its apply saves them only once applied; the hourly plan's drift
# of the Access resources is the instance's. Addresses are example.com ones; Cloudflare's API is stubbed.
RSpec.describe "Cloudflare Access runs" do
  include_context "terraform stand-ins"

  let(:account) { "0123456789abcdef0123456789abcdef" }
  let(:access) { "https://api.cloudflare.com/client/v4/accounts/#{account}/access" }
  let(:root) { fake.join("files/tf-config/tenants/shadetree") }
  let(:app_address) { %(module.access_control_shadetree.cloudflare_zero_trust_access_application.host["shadetree.example.com"]) }
  let!(:tenant) { new_tenant!("shadetree", posture: "public", state: "ready", interface_identifier: "opt9", root_written: true) }
  let!(:vm) { Instance.create!(tenant: "shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true, power_state: "on") }
  let!(:list) { AccessAllowList.create!(name: "owner-only").tap { _1.members.create!(email: "owner@example.com") } }
  let!(:apps) { stub_request(:get, "#{access}/apps?per_page=50&page=1").to_return(json([ { domain: "status.example.com" } ])) }
  let!(:idps) { stub_request(:get, "#{access}/identity_providers?per_page=50&page=1").to_return(json([ { id: "idp-otp-1", type: "onetimepin" } ])) }

  def json(result, status: 200) = { status:, body: { result:, result_info: { total_pages: 1 } }.to_json, headers: { "Content-Type" => "application/json" } }

  def host(name, allow: "owner-only") = { "hostname" => name, "allow" => allow, "session" => "24h", "bypass" => [] }

  # main's files: the root's variables.tf with Access, shared.tfvars with the account, and the instance's file.
  def main!(hostnames, account_line: %(cloudflare_account_id = "#{account}"\n))
    FileUtils.mkdir_p(root)
    fake.join("files/tf-config/shared.tfvars").write(account_line)
    root.join("variables.tf").write(Generated::TenantRoot::File.new(tenant: "shadetree", file: "variables.tf", bucket: "tf-state-example", access: true).content)
    root.join("access_control_shadetree.tf").write(Generated::AccessControlFile.new(tenant: "shadetree", name: "shadetree", hostnames:).content)
  end

  # A plan of the root: the instance, and its Access resources as actions say.
  def access_plan(actions = %w[create], drift: [])
    { "format_version" => "1.2",
      "configuration" => { "root_module" => { "module_calls" => { "shadetree" => { "source" => "../../modules/vm" }, "access_control_shadetree" => { "source" => "../../modules/access_control" } } } },
      "prior_state" => { "values" => { "root_module" => { "child_modules" => [ { "address" => "module.shadetree", "resources" => [ { "mode" => "managed", "type" => "vsphere_virtual_machine", "values" => { "num_cpus" => 2 } } ] } ] } } },
      "resource_drift" => drift,
      "resource_changes" => [ { "address" => app_address, "module_address" => "module.access_control_shadetree", "mode" => "managed", "type" => "cloudflare_zero_trust_access_application",
                                "name" => "host", "change" => { "actions" => actions, "before" => nil, "after" => { "domain" => "shadetree.example.com" }, "after_unknown" => {}, "after_sensitive" => {} } } ] }
  end

  def protect!(hostname = "shadetree.example.com")
    ChangeRequest.propose!(root: "shadetree", kind: "access_control", title: "Protect #{hostname}", actor: operator,
                           files: [ { "access_control" => { "tenant" => "shadetree", "name" => "shadetree", "hostnames" => [ host(hostname) ] } } ])
  end

  before do
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    # The plan prints the lists, as a careless provider error might: the log must show none of the addresses.
    fake.join("terraform").write(fake.join("terraform").read.sub('plan) echo "Plan: 2 to add', 'plan) echo "lists: ${TF_VAR_access_allow_lists:-}"; echo "Plan: 2 to add'))
    plan_json(access_plan)
    main!([])
  end

  it "plans the change's head with the lists its files name, as a sensitive variable, and the One-time PIN ID looked up, masking every address" do
    change = protect!
    run = Run.find_by!(job_type: "propose")
    Runs::ProposeJob.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", pr_number: 42)
    plan = tool_calls("terraform", "plan").sole
    expect(JSON.parse(plan["env"]["TF_VAR_access_allow_lists"])).to eq("owner-only" => [ "owner@example.com" ])
    expect(plan["env"]["TF_VAR_access_otp_idp_id"]).to eq("idp-otp-1")
    expect(plan["args"].grep(/\A-target/)).to eq([ "-target=module.access_control_shadetree" ])
    expect(plan["env"]["TF_VAR_cloudflare_api_token"]).to start_with("cf-token-")
    expect(lines(run).join("\n")).to include("[allow list address]")
    expect(lines(run).join("\n")).not_to include("owner@example.com")
    expect(idps.with(headers: { "Authorization" => "Bearer cf-token-#{'c' * 30}" })).to have_been_made.once
    expect(tool_calls("git", "add").sole["args"]).to eq([ "add", "--", "tf-config/tenants/shadetree/access_control_shadetree.tf" ])
    expect(fake.join("calls").read).not_to include("owner@example.com\"]") # only in the variable's value, which the stand-in records with its environment
  end

  it "refuses a hostname that has an Access application made outside op-works, at the plan" do
    change = protect!("status.example.com")
    json = access_plan
    json["resource_changes"].first["change"]["after"]["domain"] = "status.example.com"
    plan_json(json)
    Runs::ProposeJob.perform_now(Run.find_by!(job_type: "propose").id)
    expect(change.reload).to have_attributes(state: "failed", failure: "Cloudflare already has an Access application for status.example.com, made outside op-works. Remove it in Cloudflare first: nothing was changed")
    expect(apps).to have_been_made
  end

  it "refuses before Terraform runs: no One-time PIN, no account, an empty list, or a read Cloudflare refuses" do
    remove_request_stub(idps)
    stub_request(:get, "#{access}/identity_providers?per_page=50&page=1").to_return(json([ { id: "idp-gh", type: "github" } ]))
    change = protect!
    Runs::ProposeJob.perform_now(Run.find_by!(job_type: "propose").id)
    expect(change.reload.failure).to eq("Add One-time PIN under Zero Trust › Integrations › Identity providers first: the Cloudflare account has no One-time PIN login method")
    expect(tool_calls("terraform", "plan")).to be_empty

    main!([], account_line: "# no account yet\n")
    change.update!(state: "rejected")
    change = protect!
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
    expect(change.reload.failure).to eq("Set cloudflare_account_id in tf-config/shared.tfvars (the account the Cloudflare integration's test names) first")

    main!([])
    stub_request(:get, "#{access}/identity_providers?per_page=50&page=1").to_return(json([], status: 403))
    change.update!(state: "rejected")
    change = protect!
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
    expect(change.reload.failure).to eq("Cloudflare refused an Access read (HTTP 403): test the Cloudflare integration in Settings, Integrations")

    stub_request(:get, "#{access}/identity_providers?per_page=50&page=1").to_return(json([], status: 503)) # an outage isn't a refusal
    change.update!(state: "rejected")
    change = protect!
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
    expect(change.reload.failure).to eq("Cloudflare didn't answer an Access read (HTTP 503): test the Cloudflare integration in Settings, Integrations")

    list.members.delete_all
    change.update!(state: "rejected")
    change = protect!
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
    expect(change.reload.failure).to eq("shadetree uses allow list owner-only, which has no addresses in the console: an empty list lets no one in. Nothing was planned")
  end

  describe "an allow list's save" do
    let(:change) do
      ChangeRequest.propose!(root: "shadetree", kind: "access_list", title: "Save allow list owner-only", actor: operator,
                             files: [ { "access_list" => { "name" => "owner-only", "addresses" => %w[owner@example.com helper@example.com], "roots" => [ "shadetree" ] } } ])
    end

    # What a save plans: its list's Allow policy, updated in place.
    def policy_plan = access_plan(%w[update]).tap { _1["resource_changes"].first.merge!("address" => %(module.access_control_shadetree.cloudflare_zero_trust_access_policy.allow["owner-only"]),
                                                                                         "type" => "cloudflare_zero_trust_access_policy", "name" => "allow") }

    before do
      main!([ host("shadetree.example.com") ])
      plan_json(policy_plan)
    end

    it "plans main as it is with the new addresses, pushing nothing, then applies those plans and saves the list only then" do
      change
      propose = Run.where(job_type: "propose").last
      Runs::ProposeJob.perform_now(propose.id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: main_sha, base_sha: nil, pr_number: nil)
      expect(JSON.parse(tool_calls("terraform", "plan").sole["env"]["TF_VAR_access_allow_lists"])).to eq("owner-only" => %w[owner@example.com helper@example.com])
      expect(tool_calls("git").map { _1["args"].first }).to eq(%w[clone rev-parse])
      expect(lines(propose).last).to include("Main as it is, with allow list owner-only's new addresses, waits for approval.")
      expect(list.reload.addresses).to eq([ "owner@example.com" ])

      FileUtils.rm(fake.join("calls"))
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      apply = change.reload.apply_run
      Runs::ApplyJob.perform_now(apply.id)
      expect(apply.reload.state).to eq("succeeded")
      expect(change.reload).to have_attributes(state: "applied", merge_sha: nil)
      expect(tool_calls("terraform").map { _1["args"].first }).to eq(%w[init plan show apply])
      expect(list.reload.addresses).to eq(%w[helper@example.com owner@example.com])
      expect(AuditEvent.where(action: "access_list.saved").sole.changeset).to eq("addresses" => [ [ "owner@example.com" ], %w[owner@example.com helper@example.com] ], "change_request" => change.id)
      expect(lines(apply).join("\n")).to include("Allow list owner-only now has 2 addresses.")
      expect(lines(apply).join("\n")).not_to include("helper@example.com")
      expect(Run.where(job_type: "plan", root: "shadetree")).to exist
      expect(a_request(:put, %r{/merge})).not_to have_been_made
    end

    it "records a step for each tenant, then the list's (CHANGE-STEPS)", :records_steps do
      change
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
      change.reload.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(steps_of(change)).to eq([ "final_checks done", "update_access done", "save_list done" ])
      expect(change.steps.second.subject).to eq("shadetree")
    end

    it "refuses a save's plan that would do anything but update its lists' Allow policies" do
      change
      json = policy_plan
      json["resource_changes"] << json["resource_changes"].first.merge("address" => %(module.access_control_shadetree.cloudflare_zero_trust_access_policy.bypass[0]),
                                                                        "change" => { "actions" => %w[create], "after" => {} })
      plan_json(json)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
      expect(change.reload.failure).to eq("an allow list's save only updates its Allow policies, but the plan would also create module.access_control_shadetree.cloudflare_zero_trust_access_policy.bypass[0]: " \
                                          "put shadetree back as it should be first, then try again; nothing was changed")
    end

    it "refuses the list's roots' plans while a save that reached its apply is unfinished, until Plan again finishes it" do
      change
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
      expect(change.approve!(actor: operator, plan_hash: change.reload.plan_hash)).to be(true)
      answer("apply_fails", "1")
      Runs::ApplyJob.perform_now(change.reload.apply_run.id)
      expect(change.reload).to have_attributes(state: "failed", unfinished_save?: true, plan_again?: true)
      expect(ChangeRequest.plan_again).to include(change)
      expect(ChangeRequest.unfinished_saves).to eq("owner-only" => change)
      expect(list.reload.addresses).to eq([ "owner@example.com" ])

      hourly = Run.create!(job_type: "plan", parameters: { "root" => "shadetree" }, root: "shadetree", **Run.starter_columns(Audit::SYSTEM))
      Runs::PlanJob.perform_now(hourly.id)
      expect(hourly.reload).to have_attributes(state: "failed", failure_reason: "refused")
      expect(lines(hourly).join("\n")).to include("allow list owner-only's save, change ##{change.id}, didn't finish applying: Plan again on change ##{change.id}")

      fake.join("apply_fails").delete
      expect(change.plan_again!(actor: operator)).to be(true)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id) # its own plans pass the new addresses
      expect(change.reload.state).to eq("waiting_for_approval")
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run.id)
      expect(change.reload.state).to eq("applied")
      expect(ChangeRequest.unfinished_saves).to be_empty
      expect(list.reload.addresses).to eq(%w[helper@example.com owner@example.com])
    end

    it "can't reject an unfinished save; saving the old addresses again replaces it and, once applied, clears the block" do
      ChangeRequest.create!(root: "shadetree", kind: "access_control", title: "Protect", state: "applied", merge_sha: "d" * 40, merged_at: Time.current, **ChangeRequest.requested_by(operator),
                            files: [ { "access_control" => { "tenant" => "shadetree", "name" => "shadetree", "hostnames" => [ host("shadetree.example.com") ] } } ])
      change
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
      change.approve!(actor: operator, plan_hash: change.reload.plan_hash)
      answer("apply_fails", "1")
      Runs::ApplyJob.perform_now(change.reload.apply_run.id)
      fake.join("apply_fails").delete
      change.plan_again!(actor: operator)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", unfinished_save?: true)
      expect(change.reject!(actor: operator)).to be(false) # some root may have the new addresses
      expect(change.reload.state).to eq("waiting_for_approval")

      back = AccessListRequest.new(operation: "save", name: "owner-only", addresses: [ "owner@example.com" ]) # the old addresses
      again = back.submit!(actor: operator)
      expect(again).to be_a(ChangeRequest)
      expect(change.reload).to have_attributes(state: "superseded", superseded_by: again)
      expect(ChangeRequest.unfinished_saves).to eq("owner-only" => change) # until the new save is applied
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
      expect(JSON.parse(tool_calls("terraform", "plan").last["env"]["TF_VAR_access_allow_lists"])).to eq("owner-only" => [ "owner@example.com" ])
      again.approve!(actor: operator, plan_hash: again.reload.plan_hash)
      Runs::ApplyJob.perform_now(again.reload.apply_run.id)
      expect(again.reload.state).to eq("applied")
      expect(ChangeRequest.unfinished_saves).to be_empty
      expect(list.reload.addresses).to eq([ "owner@example.com" ])
      expect(AccessListRequest.new(operation: "save", name: "owner-only", addresses: [ "owner@example.com" ]).tap(&:valid?).errors.full_messages.first).to include("Nothing changes")
    end

    it "refuses a save's plan that updates another list's policy" do
      change
      plan_json(policy_plan.tap { _1["resource_changes"].first["address"] = %(module.access_control_shadetree.cloudflare_zero_trust_access_policy.allow["team"]) })
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
      expect(change.reload.failure).to include("but the plan would also update module.access_control_shadetree.cloudflare_zero_trust_access_policy.allow[\"team\"]")
    end

    it "waits for a new approval when main's plan with the new addresses is no longer the approved one, and says so when the list is gone" do
      change
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
      expect(change.reload.state).to eq("waiting_for_approval"), change.failure.to_s
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
      plan_json(policy_plan.tap { _1["resource_changes"].first["change"]["after"]["name"] = "op-works: other" })
      apply = change.reload.apply_run
      Runs::ApplyJob.perform_now(apply.id)
      expect(change.reload.state).to eq("waiting_for_approval")
      expect(apply.reload).to have_attributes(failure_reason: "needs_approval")
      expect(lines(apply).join("\n")).to include("the merged commit's plan isn't the approved one")

      change.approve!(actor: operator, plan_hash: change.plan_hash)
      list.destroy!
      AccessAllowList.create!(name: "owner-only-other")
      apply = change.reload.apply_run
      Runs::ApplyJob.perform_now(apply.id)
      expect(change.reload.state).to eq("applied") # its plans had the new addresses: only the console's list is gone
      expect(lines(apply)).to include("Allow list owner-only is gone: nothing to save.")
    end
  end

  it "refuses an access_control plan that changes anything outside its instances' modules, and an outside app on a bypass path" do
    change = protect!
    json = access_plan
    json["resource_changes"] << { "address" => "module.shadetree.vsphere_virtual_machine.this", "module_address" => "module.shadetree", "mode" => "managed", "type" => "vsphere_virtual_machine",
                                  "change" => { "actions" => %w[update], "before" => {}, "after" => {} } }
    plan_json(json)
    Runs::ProposeJob.perform_now(Run.find_by!(job_type: "propose").id)
    expect(change.reload.failure).to eq("this change only changes its instances' Cloudflare Access, but the plan would also update module.shadetree.vsphere_virtual_machine.this: " \
                                        "put shadetree back as it should be first, then try again; nothing was changed")

    change.update!(state: "rejected")
    change = protect!
    json = access_plan
    json["resource_changes"] << { "address" => %(module.access_control_shadetree.cloudflare_zero_trust_access_application.bypass["shadetree.example.com/status"]), "module_address" => "module.access_control_shadetree",
                                  "mode" => "managed", "type" => "cloudflare_zero_trust_access_application", "name" => "bypass",
                                  "change" => { "actions" => %w[create], "after" => { "domain" => "shadetree.example.com/status" } } }
    plan_json(json)
    remove_request_stub(apps)
    stub_request(:get, "#{access}/apps?per_page=50&page=1").to_return(json([ { domain: "shadetree.example.com/status" } ]))
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
    expect(change.reload.failure).to start_with("Cloudflare already has an Access application for shadetree.example.com/status, made outside op-works.")
  end

  it "plans each of its instances' modules alone, in each root, and calls a plan of a part whole" do
    files = [ %w[shadetree shadetree], %w[shadetree web-2], %w[other web-3] ].map { |tenant, name| { "access_control" => { "tenant" => tenant, "name" => name, "hostnames" => [] } } }
    change = ChangeRequest.new(root: "shadetree", kind: "access_control", files: [ *files, { "delete" => "tf-config/tenants/other/access_control_web-4.tf" } ])
    expect(AccessControl.modules(change)).to eq("shadetree" => %w[module.access_control_shadetree module.access_control_web-2], "other" => %w[module.access_control_web-3 module.access_control_web-4])

    plan_json(access_plan.merge("complete" => false))
    change = protect!
    Runs::ProposeJob.perform_now(Run.find_by!(job_type: "propose").id)
    expect(change.reload.plan_facts["also"].to_a.map { _1["address"] }).not_to include("The plan")
  end

  it "refuses a change that would take away sign-ins on main that the console doesn't know, as after its database was restored" do
    refused = lambda do |change|
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
      change.reload.failure
    end
    main!([ host("a.example.com"), host("b.example.com") ])
    expect(refused.(protect!)).to eq("main has sign-ins for a.example.com and b.example.com on shadetree that the console doesn't know, as after a restored backup, and this change would take them away. Nothing was changed")
    expect(tool_calls("git", "push") + tool_calls("terraform", "plan")).to be_empty

    known = protect!("a.example.com").tap { _1.update!(state: "applied", merge_sha: "c" * 40, merged_at: 1.hour.ago) }
    expect(refused.(protect!)).to start_with("main has a sign-in for b.example.com on shadetree that the console doesn't know")
    known.update!(files: [ { "access_control" => { "tenant" => "shadetree", "name" => "shadetree", "hostnames" => [ host("a.example.com"), host("b.example.com") ] } } ])
    expect(refused.(protect!)).to be_nil # it takes them away, as it says
  end

  describe "a change on main" do
    def merged!(hostnames, state: "failed", ago: 1.hour)
      protect!.tap { |change| change.update!(state:, files: [ { "access_control" => { "tenant" => "shadetree", "name" => "shadetree", "hostnames" => hostnames.map { host(_1) } } } ], merge_sha: "c" * 40, merged_at: ago.ago) }
    end

    def again(change)
      expect(change.reload.plan_again!(actor: operator)).to be(true)
      Run.where(job_type: "propose").order(:id).last.tap { Runs::ProposeJob.perform_now(_1.id) }.reload.tap { change.reload }
    end

    def app(domain, *decisions) = { domain:, policies: decisions.map { { decision: _1 } } }

    def hosts = AccessControl.new(vm).hosts.map(&:hostname)

    it "ends once it was changed back on GitHub, planning nothing, and the console no longer has its hostname" do
      merged!([ "shadetree.example.com" ], state: "applied", ago: 2.hours)
      stopped = merged!([ "shadetree.example.com", "odd.example.com" ])
      expect(hosts).to eq([ "shadetree.example.com", "odd.example.com" ])
      main!([ host("shadetree.example.com") ])
      expect(again(stopped)).to have_attributes(state: "failed", failure_said: "main no longer has it: nothing was changed")
      expect(stopped).to have_attributes(state: "superseded", superseded_by: nil, failure: "Main no longer has it, so it ended. Nothing more was done.")
      expect(tool_calls("terraform", "plan")).to be_empty
      expect([ hosts, AccessControl.new(vm).pending_change, AccessControl.claims.keys ]).to eq([ [ "shadetree.example.com" ], nil, [ "shadetree.example.com" ] ])
    end

    it "ends the first there ever was, with its file gone" do
      stopped = merged!([ "odd.example.com" ])
      root.join("access_control_shadetree.tf").delete
      again(stopped)
      expect([ stopped.state, AccessControl.new(vm).installed? ]).to eq([ "superseded", false ])
    end

    it "goes on when main has it, or anything else than what was there before it" do
      stopped = merged!([ "shadetree.example.com" ])
      [ [ "shadetree.example.com" ], [ "shadetree.example.com", "by-hand.example.com" ] ].each do |there|
        main!(there.map { host(_1) })
        again(stopped)
        expect([ stopped.failure, stopped.state ]).to eq([ nil, "waiting_for_approval" ])
        stopped.update!(state: "failed")
      end
    end

    # Three on main, each in the place of the one before it, as none could be applied.
    it "opens the one again that main has then, whose place it took, and ends those between" do
      first = merged!([ "a.example.com" ], ago: 3.hours).tap { _1.update!(state: "superseded") }
      second = merged!([ "a.example.com", "b.example.com" ], ago: 2.hours).tap { _1.update!(state: "superseded") }
      third = merged!([ "a.example.com", "b.example.com", "c.example.com" ])
      first.update!(superseded_by: second)
      second.update!(superseded_by: third)
      main!([ host("a.example.com") ])
      again(third)
      expect([ first, second, third ].map { [ _1.reload.state, _1.superseded_by_id ] }).to eq([ [ "failed", nil ], [ "superseded", nil ], [ "superseded", nil ] ])
      expect([ hosts, AccessControl.new(vm).pending_change ]).to eq([ [ "a.example.com" ], first ])
    end

    it "is set up by a policy that is saved again, with no pull request, and planned alone" do
      merged!([ "shadetree.example.com" ], state: "rejected")
      main!([ host("shadetree.example.com") ])
      Integration.for("cloudflare").update_columns(check_results: [ { "access_account" => { "id" => account } }, { "ok" => true, "text" => "Lists Access applications", "access_apps" => { "domains" => "" } },
                                                                    { "ok" => true, "text" => "Lists identity providers", "access_login" => { "onetimepin" => "yes" } } ], last_checked_at: 1.minute.from_now)
      form = AccessControlRequest.new(instance: vm, operation: "edit", hostname: "shadetree.example.com", allow: "owner-only", session: "24h")
      change = form.submit!(actor: operator) || raise(form.errors.full_messages.to_sentence)
      checked = Run.where(job_type: "propose").order(:id).last
      Runs::ProposeJob.perform_now(checked.id)
      expect(checked.reload).to have_attributes(state: "succeeded", failure_said: nil)
      expect(lines(checked).last).to end_with("Main as it is waits for approval.")
      expect(change.reload).to have_attributes(state: "waiting_for_approval", failure: nil, pr_number: nil)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
      run = Run.where(job_type: "apply").order(:id).last
      Runs::ApplyJob.perform_now(run.id)
      expect([ run.reload.failure_said, change.reload.state ]).to eq([ nil, "applied" ])
      expect(tool_calls("terraform", "plan").map { _1["args"].grep(/\A-target/) }.uniq).to eq([ [ "-target=module.access_control_shadetree" ] ])
      expect(tool_calls("git", "push")).to be_empty
      expect(AccessControl.new(vm).in_place?("shadetree.example.com")).to be(true)
    end

    it "says of a hostname that loses its sign-in whether Cloudflare still asks for one, with an application that Terraform doesn't have" do
      open = %w[e.example.com f.example.com g.example.com h.example.com i.open.example.com j.mixed.example.com]
      merged!([ "a.example.com", "b.example.com", "c.example.com", "d.other.example.com", *open ], state: "applied")
      plan_json(access_plan(%w[delete]).tap { |json| json["resource_changes"].first["change"].merge!("before" => { "domain" => "c.example.com" }, "after" => nil) })
      stub_request(:get, "#{access}/apps?per_page=50&page=1").to_return(json([
        app("a.example.com", "allow", "deny"), app("b.example.com/admin", "allow"), app("*.other.example.com", "allow"), app("*.example.com", "bypass"),
        app("e.example.com", "allow", "bypass"), app("f.example.com"), { domain: "g.example.com" }, app("h.example.com", nil), app("*.open.example.com", "bypass"),
        app("j.mixed.example.com", "bypass"), app("*.mixed.example.com", "allow")
      ]))
      change = protect!("shadetree.example.com")
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
      facts = change.reload.plan_facts
      expect(facts["effects"].map { _1["text"] }).to match_array([ "b.example.com", "c.example.com", *open ].map { "#{_1} is open to anyone who can reach it" })
      expect(facts["rows"].select { _1["value"] == "Still asks for a sign-in" }.map { [ _1["label"], _1["note"] ] }).to eq(%w[a.example.com d.other.example.com].map { [ _1, "By an application in Cloudflare that the console doesn't manage" ] })
    end
  end

  it "saves an emptied list once the change removing its hostnames' protection is applied" do
    change = ChangeRequest.create!(root: "shadetree", kind: "access_control", title: "Remove the last address", state: "applied", **ChangeRequest.requested_by(operator),
                                   files: [ { "access_control" => { "tenant" => "shadetree", "name" => "shadetree", "hostnames" => [] } }, { "access_list" => { "name" => "owner-only", "addresses" => [] } } ])
    job = Runs::ApplyJob.new
    run = Run.create!(job_type: "apply", parameters: { "root" => "shadetree", "change_request" => change.id }, root: "shadetree", state: "running", **Run.starter_columns(operator))
    log = RunLog.new(run)
    job.send(:list_saved, change, run, log)
    expect(list.reload.addresses).to be_empty
  end

  it "plans a root's Access hourly with the console's lists, and records its drift on the instance's Configuration" do
    main!([ host("shadetree.example.com") ])
    drifted = { "address" => app_address, "module_address" => "module.access_control_shadetree", "mode" => "managed", "type" => "cloudflare_zero_trust_access_application",
                "change" => { "actions" => %w[update], "before" => { "session_duration" => "24h" }, "after" => { "session_duration" => "6h" } } }
    json = access_plan(%w[update], drift: [ drifted ])
    json["resource_changes"].first["change"].merge!("before" => { "session_duration" => "6h" }, "after" => { "session_duration" => "24h" }) # which applying main puts back
    plan_json(json)
    run = Run.create!(job_type: "plan", parameters: { "root" => "shadetree" }, root: "shadetree", **Run.starter_columns(Audit::SYSTEM))
    Runs::PlanJob.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
    expect(JSON.parse(tool_calls("terraform", "plan").sole["env"]["TF_VAR_access_allow_lists"])).to eq("owner-only" => [ "owner@example.com" ])
    expect(vm.reload.drift).to eq([ { "kind" => "outside", "resource" => app_address, "setting" => "Other settings", "names" => [ "session_duration" ] } ])
    expect(AccessControl.new(vm).drift_for("shadetree.example.com").size).to eq(1)
  end

  it "doesn't look anything up for a root without Cloudflare Access" do
    root.join("access_control_shadetree.tf").delete
    run = Run.create!(job_type: "plan", parameters: { "root" => "shadetree" }, root: "shadetree", **Run.starter_columns(Audit::SYSTEM))
    Runs::PlanJob.perform_now(run.id)
    expect(tool_calls("terraform", "plan").sole["env"]).not_to include("TF_VAR_access_allow_lists")
    expect(idps).not_to have_been_made
  end
end

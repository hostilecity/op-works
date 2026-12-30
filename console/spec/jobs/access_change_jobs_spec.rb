require "rails_helper"

# An access change (ACCESS-POLICIES, ADR 0016): the network project's access file on a branch, planned with OPNsense's
# credential, and applied after approval like any change.
RSpec.describe "Access change jobs" do
  include_context "terraform stand-ins"

  let(:state) { { "network" => "protected", "host" => "fleet-vm.hostilecity.net", "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } }, "grants" => [], "egress" => [] } }
  let(:opnsense_plan) do
    { "format_version" => "1.2", "resource_changes" => [ { "address" => "module.access_fleet.opnsense_firewall_alias.host", "module_address" => "module.access_fleet",
                                                           "mode" => "managed", "type" => "opnsense_firewall_alias", "change" => { "actions" => [ "create" ], "before" => nil, "after" => {} } } ],
      "configuration" => { "root_module" => {} }, "prior_state" => { "values" => { "root_module" => { "child_modules" => [] } } } }
  end

  before do
    Integration.transaction { Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator) }
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/network"))
    plan_json(opnsense_plan)
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
  end

  it "refuses an access change's plan that changes anything outside the access files, or removes a tenant's objects (review of #230)" do
    propose = lambda do
      change = ChangeRequest.propose!(root: "network", title: "Expose postgres on fleet", kind: "access", actor: operator,
                                      files: [ { "access" => { "name" => "fleet", "state" => state } } ])
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
      change.reload.tap { _1.update_columns(state: "rejected") }
    end
    change_of = ->(address, actions) { { "address" => address, "module_address" => address[/\Amodule\.[^.]+/], "mode" => "managed", "type" => "opnsense_firewall_filter", "change" => { "actions" => actions } } }
    plan_json(opnsense_plan.merge("resource_changes" => opnsense_plan["resource_changes"] + [ change_of.("module.tenant[\"fleet\"].opnsense_firewall_filter.last[0]", [ "delete" ]) ]))
    expect(propose.()).to have_attributes(state: "rejected", failure: start_with("the plan would remove module.tenant[\"fleet\"].opnsense_firewall_filter.last[0], which an access change never does"))
    plan_json(opnsense_plan.merge("resource_changes" => opnsense_plan["resource_changes"] + [ change_of.("module.tenant[\"fleet\"].opnsense_firewall_filter.web[\"80\"]", [ "update" ]) ]))
    expect(propose.().failure).to eq("the plan also changes module.tenant[\"fleet\"].opnsense_firewall_filter.web[\"80\"], outside the access files: put the network rules back as main has " \
                                     "them first (tf-config/bin/tf network), then try again; nothing was changed")
  end

  # ACCESS-PORTS: a tenant's migration writes its file and deletes its VMs', and its plan may only move and update.
  it "plans a migration of a tenant's VMs' access files, refusing any plan that would create or destroy" do
    new_tenant!("shadetree")
    vm = placed_vm!("shadetree", "stg-shadetree")
    vm_state = state.merge("network" => "tenant", "tenant" => "shadetree", "host" => "stg-shadetree-vm.hostilecity.net",
                           "grants" => [ { "id" => "g000001", "exposure" => "postgres", "from" => "network", "source" => "public" } ])
    vm_file!("stg-shadetree", vm_state)
    fake.join("files/tf-config/projects/network/access_stg-shadetree.tf").write(Generated::AccessFile.new(name: "stg-shadetree", state: vm_state).content)
    change_of = ->(address, actions) { { "address" => address, "module_address" => address[/\Amodule\.[^.]+/], "mode" => "managed", "type" => "opnsense_firewall_filter", "change" => { "actions" => actions } } }
    moved = [ change_of.("module.access_tenant_shadetree.opnsense_firewall_filter.targets[\"g000001\"]", [ "update" ]),
              change_of.("module.access_tenant_shadetree.opnsense_firewall_alias.hosts[\"stg-shadetree\"]", [ "no-op" ]) ]
    plan_json(opnsense_plan.merge("resource_changes" => moved))
    change = AccessMigration.new(tenant: Tenant.find_by!(key: "shadetree")).submit!(actor: operator)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", failure: nil)
    expect(vm.port_exposures.sole.name).to eq("postgres")
    run = Run.where(job_type: "propose").order(:id).last
    expect(lines(run)).to include("Created tf-config/projects/network/access_tenant_shadetree.tf", "Deleted tf-config/projects/network/access_stg-shadetree.tf")

    change.update_columns(state: "rejected")
    plan_json(opnsense_plan.merge("resource_changes" => moved + [ change_of.("module.access_tenant_shadetree.opnsense_firewall_filter.targets[\"t000009\"]", [ "create" ]),
                                                                  change_of.("module.access_stg-shadetree.opnsense_firewall_filter.egress[\"e000001\"]", [ "delete" ]) ]))
    again = AccessMigration.new(tenant: Tenant.find_by!(key: "shadetree")).submit!(actor: operator)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    expect(again.reload.failure).to eq("a migration may only move its objects and update their descriptions, but the plan would " \
                                       "create module.access_tenant_shadetree.opnsense_firewall_filter.targets[\"t000009\"] " \
                                       "and delete module.access_stg-shadetree.opnsense_firewall_filter.egress[\"e000001\"]: nothing was changed")

    # An update beyond the description, or of an object outside the tenant's module and its VMs' old ones, is refused too.
    again.update_columns(state: "rejected")
    beyond = change_of.("module.access_tenant_shadetree.opnsense_firewall_filter.targets[\"g000001\"]", [ "update" ])
                      .deep_merge("change" => { "before" => { "description" => "opw stg-shadetree grant", "sequence" => 5000, "id" => "u1" },
                                                "after" => { "description" => "opw shadetree rule", "sequence" => 4000, "id" => nil }, "after_unknown" => { "id" => true } })
    described = beyond.deep_merge("change" => { "after" => { "sequence" => 5000 } })
    outside = change_of.("module.access_other-vm.opnsense_firewall_filter.egress[\"e000009\"]", [ "update" ])
    plan_json(opnsense_plan.merge("resource_changes" => [ described ]))
    ok = AccessMigration.new(tenant: Tenant.find_by!(key: "shadetree")).submit!(actor: operator)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    expect(ok.reload).to have_attributes(state: "waiting_for_approval", failure: nil) # the description, and an id the plan can't know yet
    ok.update_columns(state: "rejected")
    plan_json(opnsense_plan.merge("resource_changes" => [ beyond, outside ]))
    third = AccessMigration.new(tenant: Tenant.find_by!(key: "shadetree")).submit!(actor: operator)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
    expect(third.reload.failure).to eq("a migration may only move its objects and update their descriptions, but the plan would " \
                                       "update module.access_tenant_shadetree.opnsense_firewall_filter.targets[\"g000001\"] beyond its description " \
                                       "and update module.access_other-vm.opnsense_firewall_filter.egress[\"e000009\"]: nothing was changed")
  end

  # Owner bug (2026-12-16): a note-only edit wrote the same bytes, so its change was refused as "nothing to change". The
  # tenant's file holds its notes now: the change writes the file again and waits for approval like any other.
  it "proposes a note's edit of a tenant's file as a change of the file" do
    new_tenant!("shadetree")
    main = { "tenant" => "shadetree", "vms" => {}, "rules" => [], "egress" => [ { "id" => "e000001", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP", "reason" => "Errors" } ] }
    tenant_file!("shadetree", main)
    fake.join("files/tf-config/projects/network/access_tenant_shadetree.tf").write(Generated::TenantAccessFile.new(tenant: "shadetree", state: main).content)
    OpnsenseAlias.create!(name: "Sentry", alias_type: "host", seen_at: Time.current)
    change = TenantAccessRequest.new(tenant: Tenant.find_by!(key: "shadetree"), operation: "note", params: { id: "e000001", reason: "Errors and traces" }).submit!(actor: operator)
    plan_json(opnsense_plan.merge("resource_changes" => [])) # a note changes nothing in OPNsense
    run = Run.where(job_type: "propose").order(:id).last
    Runs::ProposeJob.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", failure: nil)
    expect(lines(run)).to include("Updated tf-config/projects/network/access_tenant_shadetree.tf")
  end

  # Change #13 (#264): its plan refused because main's network project wasn't applied, the owner saw no Plan again and
  # made a new request, leaving the pull request open. Now the refusal keeps the pushed head, and Plan again plans that
  # head again; a pull request gone, conflicting or moved ends the change for good, and a worker run closes it.
  it "keeps a plan refused for main's network project for Plan again, which plans the pull request's head again (CHANGE-PR-CLEANUP)" do
    change_of = ->(address, actions) { { "address" => address, "module_address" => address[/\Amodule\.[^.]+/], "mode" => "managed", "type" => "opnsense_firewall_filter", "change" => { "actions" => actions } } }
    plan_json(opnsense_plan.merge("resource_changes" => opnsense_plan["resource_changes"] + [ change_of.("module.tenant[\"fleet\"].opnsense_firewall_filter.web[\"80\"]", [ "update" ]) ]))
    change = ChangeRequest.propose!(root: "network", title: "Expose postgres on fleet", kind: "access", actor: operator, files: [ { "access" => { "name" => "fleet", "state" => state } } ])
    Runs::ProposeJob.perform_now(Run.find_by!(job_type: "propose").id)
    expect(change.reload).to have_attributes(state: "failed", pr_number: 42, replan_head_sha: "b" * 40, plan_again?: true, replan?: true, pull_live?: true)
    expect(Run.where(job_type: "pull_close")).to be_empty
    expect(ChangeRequest.plan_again).to eq([ change ])

    pull = ->(**values) { stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: { merged: false, state: "open", mergeable: true, mergeable_state: "clean", head: { ref: change.branch, repo: { full_name: "hostilecity/op-works" } }, base: { ref: "main" } }.merge(values).to_json) }
    pull.()
    plan_json(opnsense_plan) # main's network project applied by hand since
    expect(change.plan_again!(actor: operator)).to be(true)
    again = Run.where(job_type: "propose").order(:id).last
    Runs::ProposeJob.perform_now(again.id)
    expect(again.reload).to have_attributes(state: "succeeded", commit_sha: "b" * 40)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "b" * 40, base_sha: "b" * 40, plan_run: again, replan_head_sha: nil)
    expect(tool_calls("git", "fetch").last["args"]).to eq([ "fetch", "--depth", "2", "origin", "refs/heads/#{change.branch}" ])
    expect(tool_calls("git", "push").size).to eq(1) # nothing pushed again
    expect(lines(again).last).to end_with("Pull request #42's head, planned again, waits for approval.")

    replan = lambda do
      change.update_columns(state: "failed", replan_head_sha: "b" * 40)
      change.plan_again!(actor: operator)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
      change.reload
    end
    { { state: "closed" } => "was closed on GitHub:", { merged: true, state: "closed" } => "was merged outside the console, so main now holds its file: check main, then",
      { mergeable: false, mergeable_state: "dirty" } => "conflicts with main, so it can never merge:" }.each do |values, said|
      pull.(**values)
      expect(replan.()).to have_attributes(state: "failed", failure: "pull request #42 #{said} make a new request if it's still needed; nothing was planned", replan_head_sha: nil, plan_again?: false)
    end
    pull.(mergeable: nil, mergeable_state: "unknown") # GitHub hasn't worked it out yet: not a conflict, so it's planned
    expect(replan.()).to have_attributes(state: "waiting_for_approval", replan_head_sha: nil)
    answer("head", "e" * 40) # someone pushed to its branch
    expect(replan.().failure).to eq("#{change.branch} is at eeeeeee, not the bbbbbbb the console pushed: nothing was changed; make a new request")
    expect(Run.where(job_type: "pull_close").count).to eq(4)

    change.update_columns(state: "failed", replan_head_sha: "b" * 40)
    expect(change.reject!(actor: operator)).to be(true)
    expect(change.reload).to have_attributes(state: "rejected", replan_head_sha: nil)
    expect(Run.where(job_type: "pull_close").count).to eq(5)
  end

  it "writes the access file on a branch and plans the network project with OPNsense's key, not vSphere's" do
    change = ChangeRequest.propose!(root: "network", title: "Expose postgres on fleet", kind: "access", actor: operator,
                                    files: [ { "access" => { "name" => "fleet", "state" => state } } ])
    run = Run.find_by!(job_type: "propose")
    Runs::ProposeJob.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "succeeded", root: "network")
    expect(change.reload).to have_attributes(state: "waiting_for_approval", pr_number: 42)
    expect(tool_calls("git", "add").sole["args"]).to eq([ "add", "--", "tf-config/projects/network/access_fleet.tf" ])
    plan = tool_calls("terraform", "plan").sole
    expect(plan["dir"]).to end_with("/repo/tf-config/projects/network")
    expect(plan["env"]).to include("TF_VAR_opnsense_api_key" => "k" * 20)
    expect(plan["env"].keys).not_to include("TF_VAR_vsphere_password")
  end

  it "records the network project's tenant settings from plans of main only, never a pull request's head (ACCESS-V3)" do
    plan_json(opnsense_plan.merge("variables" => { "tenant_management" => { "value" => { "legacy_protected" => { "interface" => "lan", "net" => "10.27.0.0/24" }, "bad" => "x" } },
                                                   "tenant_baseline" => { "value" => { "fleet_agent" => { "net" => "10.27.0.5", "port" => 443, "protocol" => "TCP" } } },
                                                   "network_interfaces" => { "value" => { "public" => "opt1", "vpn" => "opt20" } } }))
    old = NetworkSetting.create!(management: {}, baseline: {}, read_at: 1.day.ago)
    ChangeRequest.propose!(root: "network", title: "Expose postgres on fleet", kind: "access", actor: operator, files: [ { "access" => { "name" => "fleet", "state" => state } } ])
    Runs::ProposeJob.perform_now(Run.find_by!(job_type: "propose").id)
    expect(NetworkSetting.sole).to have_attributes(id: old.id, management: {}, vpn_interface: nil) # the pull request's head: not recorded

    plan = Runs.start!(job_type: "plan", parameters: { root: "network" }, actor: operator)
    Runs::PlanJob.perform_now(plan.id)
    expect(NetworkSetting.sole).to have_attributes(management: { "legacy_protected" => { "interface" => "lan", "net" => "10.27.0.0/24" } },
                                                   baseline: { "fleet_agent" => { "net" => "10.27.0.5", "port" => "443", "protocol" => "TCP" } }, vpn_interface: "opt20", run_id: plan.id)
    expect(NetworkSetting.record!(Runs::TerraformPlan.new({ "variables" => { "tenant_management" => { "value" => [] } } }))).to have_attributes(management: {}, baseline: {}, run_id: nil)
  end

  describe "a rule that joins the open change (ACCESS-V3, a tenant's file since ACCESS-PORTS)" do
    let!(:fleet) { new_tenant!("fleet") }
    let(:tenant_state) { { "tenant" => "fleet", "vms" => {}, "rules" => [], "egress" => [ { "id" => "e000001", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP" } ] } }

    before { %w[Stripe Github].each { OpnsenseAlias.create!(name: _1, alias_type: "host", seen_at: Time.current) } }

    def aliases_of(change) = change.files.first.dig("tenant_access", "state", "egress").map { _1["alias"] }
    let(:pull) { { head: { ref: "", repo: { full_name: "hostilecity/op-works" } }, base: { ref: "main" }, state: "open", merged: false, html_url: "https://github.com/hostilecity/op-works/pull/42" } }

    def joined
      change = ChangeRequest.propose!(root: "network", title: "Allow fleet out to Sentry", kind: "access", actor: operator, files: [ { "tenant_access" => { "tenant" => "fleet", "state" => tenant_state } } ])
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "b" * 40, base_sha: main_sha, joined_from: nil)
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: pull.deep_merge(head: { ref: change.branch }).to_json)
      form = TenantAccessRequest.new(tenant: fleet, operation: "egress", params: { aliases: [ "Stripe" ], ports: "443", protocol: "TCP" })
      expect(form.submit!(actor: operator)).to eq(change), form.errors.full_messages.to_sentence
      expect(change.reload).to have_attributes(state: "proposing", title: "Allow fleet out to Sentry; allow fleet out to Stripe")
      expect(change.joined_from).to eq("operations" => [ "Allow fleet out to Stripe" ])
      expect(aliases_of(change)).to contain_exactly("Sentry", "Stripe")
      expect(AuditEvent.where(action: Audit::Actions::CHANGE_JOINED).sole.changeset).to include("operation" => "egress")
      FileUtils.rm_f(fake.join("calls"))
      change
    end

    # The branch, as the next run finds it, holds the change's file.
    def on_branch!(change, head = nil)
      file = fake.join("files/tf-config/projects/network/access_tenant_fleet.tf")
      FileUtils.mkdir_p(file.dirname)
      file.write(change.file_operations.sole.last.content)
      answer("fetch_head", head) if head
    end

    def propose = Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)

    it "pushes the new file as a commit on the change's branch, updates its pull request, and plans the head again" do
      change = joined
      answer("fetch_head", "b" * 40)
      answer("next_head", "e" * 40)
      update = stub_request(:patch, "https://api.github.com/repos/hostilecity/op-works/pulls/42")
               .with { |r| JSON.parse(r.body).then { _1["title"] == change.title && _1["body"].include?("access_tenant_fleet.tf") } }.to_return(status: 200, body: "{}")
      propose
      expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "e" * 40, base_sha: main_sha, pr_number: 42, joined_from: nil)
      expect(update).to have_been_requested
      expect(tool_calls("git").map { _1["args"].first(2) }).to include([ "fetch", "--depth" ], [ "checkout", "-B" ], [ "commit", "-m" ], [ "push", "origin" ])
      expect(tool_calls("git", "checkout").sole["args"]).to eq([ "checkout", "-B", change.branch, "b" * 40 ])
      expect(tool_calls("git", "commit").sole["args"][2]).to eq("Allow fleet out to Stripe")
    end

    it "keeps the rule when nothing was pushed, for Try again to write first, and never waits without it" do
      change = joined
      answer("fetch_head", "f" * 40)
      propose
      expect(change.reload).to have_attributes(state: "failed", replan?: true, plan_again?: true, replan_head_sha: nil, joined_from: { "operations" => [ "Allow fleet out to Stripe" ] },
                                               failure: "#{change.branch} isn't at the commit the console last pushed (bbbbbbb): nothing was pushed")
      expect(aliases_of(change)).to eq(%w[Sentry Stripe])
      expect(tool_calls("git", "push")).to be_empty
      expect(Run.where(job_type: "pull_close")).to be_empty

      answer("fetch_head", "b" * 40)
      answer("next_head", "e" * 40)
      stub_request(:patch, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: "{}")
      expect(change.plan_again!(actor: operator)).to be(true)
      propose
      expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "e" * 40, base_sha: main_sha, joined_from: nil, failure: nil)
      expect(tool_calls("git", "commit").sole["args"][2]).to eq("Allow fleet out to Stripe")
    end

    it "keeps the pushed head for Plan again when the change fails after the push, and ends it for good when its pull request was closed" do
      change = joined
      answer("fetch_head", "b" * 40)
      answer("next_head", "e" * 40)
      stub_request(:patch, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: "{}")
      change_of = { "address" => "module.tenant[\"fleet\"].opnsense_firewall_filter.web[\"80\"]", "module_address" => "module.tenant", "mode" => "managed", "type" => "opnsense_firewall_filter",
                    "change" => { "actions" => [ "update" ] } }
      plan_json(opnsense_plan.merge("resource_changes" => opnsense_plan["resource_changes"] + [ change_of ])) # main's network project not applied
      propose
      expect(change.reload).to have_attributes(state: "failed", head_sha: "e" * 40, replan_head_sha: "e" * 40, joined_from: nil, replan?: true, title: "Allow fleet out to Sentry; allow fleet out to Stripe")
      expect(aliases_of(change)).to contain_exactly("Sentry", "Stripe")

      plan_json(opnsense_plan) # applied by hand since: Plan again plans the pushed head, pushing nothing
      on_branch!(change, "e" * 40)
      expect(change.plan_again!(actor: operator)).to be(true)
      propose
      expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "e" * 40, base_sha: main_sha, replan_head_sha: nil)
      expect(tool_calls("git", "push").size).to eq(1)

      other = joined_again(change)
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: pull.deep_merge(head: { ref: change.branch }, state: "closed").to_json)
      answer("fetch_head", "e" * 40)
      answer("next_head", "f" * 40)
      propose
      expect(other.reload).to have_attributes(state: "failed", head_sha: "f" * 40, replan_head_sha: nil, plan_again?: false,
                                              failure: "pull request #42 was closed on GitHub: make a new request if it's still needed")
    end

    it "applies a joined change planned again without asking again, when main didn't move" do
      change = joined
      answer("fetch_head", "b" * 40)
      answer("next_head", "e" * 40)
      stub_request(:patch, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: "{}")
      change_of = { "address" => "module.tenant[\"fleet\"].opnsense_firewall_filter.web[\"80\"]", "module_address" => "module.tenant", "mode" => "managed", "type" => "opnsense_firewall_filter",
                    "change" => { "actions" => [ "update" ] } }
      plan_json(opnsense_plan.merge("resource_changes" => opnsense_plan["resource_changes"] + [ change_of ]))
      propose
      plan_json(opnsense_plan)
      on_branch!(change.reload, "e" * 40)
      change.plan_again!(actor: operator)
      propose
      expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "e" * 40, base_sha: main_sha)

      stub_ci(ci_passed, branch: change.branch, head: "e" * 40)
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
      answer("head", "c" * 40) # main after the merge, whose first parent is main_sha: main didn't move
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
      Runs::ApplyJob.perform_now(change.reload.apply_run.id)
      expect(change.reload).to have_attributes(state: "applied", merge_sha: "c" * 40)
      expect(tool_calls("terraform", "apply")).to be_one
    end

    # Owner, 2026-12-23: "Add outbound rule" was off for the minute the change was being planned.
    describe "while its run prepares it" do
      before do
        # The branch as it was last pushed.
        git = fake.join("git")
        git.write(git.read.sub('echo "pushed" ;;', %(cp "#{fake}/head" "#{fake}/fetch_head"; echo "pushed" ;;)))
      end

      def add(name, **) = TenantAccessRequest.new(tenant: fleet, operation: "egress", params: { aliases: [ name ], ports: "443", protocol: "TCP", ** }).then { |form| form.submit!(actor: operator) || raise(form.errors.full_messages.to_sentence) }

      def opened
        change = add("Stripe")
        stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: pull.deep_merge(head: { ref: change.branch }).to_json)
        @updates = stub_request(:patch, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: "{}")
        change
      end

      # Runs each block once, at the plan it is the turn of, as rules that join while Terraform plans.
      def during_plans(*blocks)
        allow_any_instance_of(Runs::ProposeJob).to receive(:plan_change).and_wrap_original do |plan, *args, **options|
          plan.call(*args, **options).tap { blocks.shift&.call }
        end
      end

      it "takes every rule that joins meanwhile, all in one more plan of the same run, and waits only with them all" do
        change = opened
        states = []
        during_plans(lambda do
          add("Github")
          5.times { |i| add("Github", ports: (9000 + i).to_s) }
          states << change.reload.state
          answer("next_head", "c" * 40)
        end, -> { states << change.reload.state })
        propose
        expect(states).to eq(%w[proposing proposing])
        expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "c" * 40, base_sha: main_sha, pr_number: 42, joined_from: nil, failure: nil)
        expect(aliases_of(change)).to eq([ "Stripe", *[ "Github" ] * 6 ])
        expect(tool_calls("terraform", "plan").size).to eq(2)
        expect(tool_calls("git", "push").size).to eq(2)
        expect(Run.where(job_type: "propose").sole).to have_attributes(state: "succeeded", commit_sha: "c" * 40)
        expect(@updates).to have_been_made.once # the first opened it
        expect(lines(Run.where(job_type: "propose").sole)).to include("Rules were added meanwhile: preparing them all.")
      end

      it "skips the plan of a file that is behind already when it is pushed" do
        change = opened
        opening = stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return do
          add("Github") unless aliases_of(change.reload).include?("Github")
          { status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" } }
        end
        propose
        expect(opening).to have_been_made.once
        expect(change.reload).to have_attributes(state: "waiting_for_approval", joined_from: nil)
        expect(tool_calls("terraform", "plan").size).to eq(1)
      end

      it "keeps a rule that joined as its plan failed, to be written first" do
        change = opened
        during_plans(-> { add("Github") && raise(Runs::Failure.new("exit_status", "terraform plan exited with status 1")) })
        propose
        expect(change.reload).to have_attributes(state: "failed", replan?: true, replan_head_sha: nil, joined_from: { "operations" => [ "Allow fleet out to Github" ] })
        expect(aliases_of(change)).to eq(%w[Stripe Github])
        change.plan_again!(actor: operator)
        propose
        expect(change.reload).to have_attributes(state: "waiting_for_approval", pr_number: 42)
        expect(tool_calls("git", "commit").map { _1["args"][2] }).to eq([ "Allow fleet out to Stripe", "Allow fleet out to Github" ])
      end

      it "takes a rule that joins while a pushed head is planned again" do
        change = opened
        during_plans(-> { raise Runs::Failure.new("refused", "main's network project isn't applied", plan_again: true) }, lambda do
          expect(change.reload).to have_attributes(state: "proposing", joined_from: { "operations" => [] })
          add("Github")
          answer("next_head", "c" * 40)
        end)
        propose
        expect(change.reload).to have_attributes(state: "failed", head_sha: "b" * 40, replan_head_sha: "b" * 40, joined_from: nil)
        on_branch!(change)
        expect(change.plan_again!(actor: operator)).to be(true)
        propose
        expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "c" * 40, base_sha: main_sha, replan_head_sha: nil, joined_from: nil)
        expect(aliases_of(change)).to eq(%w[Stripe Github])
        expect(tool_calls("git", "commit").map { _1["args"][2] }).to eq([ "Allow fleet out to Stripe", "Allow fleet out to Github" ])

        change.update_columns(state: "failed", replan_head_sha: "c" * 40)
        stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42")
          .to_return(status: 200, body: pull.deep_merge(head: { ref: change.branch }, mergeable: false, mergeable_state: "dirty").to_json)
        change.plan_again!(actor: operator)
        propose
        expect(change.reload).to have_attributes(state: "failed", plan_again?: false, failure: start_with("pull request #42 conflicts with main"))
      end

      it "goes on from a first push whose answer never came, made or not, and from a pull request that wasn't opened" do
        change = opened
        FileUtils.touch(fake.join("push_fails"))
        propose
        expect(change.reload).to have_attributes(state: "failed", head_sha: nil, replan?: true, joined_from: { "operations" => [ "Allow fleet out to Stripe" ], "pushing" => "b" * 40, "base" => main_sha })
        FileUtils.rm(fake.join("push_fails"))
        answer("head", main_sha) # a new clone's
        change.plan_again!(actor: operator) # GitHub has no such branch: made from main again
        stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 502, body: "{}")
        propose
        expect(change.reload).to have_attributes(state: "failed", head_sha: "b" * 40, base_sha: main_sha, pr_number: nil, replan?: true)
        change.update!(head_sha: nil, base_sha: nil, joined_from: { "operations" => [ "Allow fleet out to Stripe" ], "pushing" => "b" * 40, "base" => main_sha }) # as if that push's answer was lost

        git = fake.join("git")
        git.write(git.read.sub("  push)", "  ls-remote) echo '#{'b' * 40} refs/heads/x' ;;\n  push)"))
        on_branch!(change)
        stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
        pushes = tool_calls("git", "push").size
        change.plan_again!(actor: operator)
        propose
        expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "b" * 40, base_sha: main_sha, pr_number: 42)
        expect(tool_calls("git", "push").size).to eq(pushes)
      end

      it "ends a change whose rules were all taken out before anything was pushed" do
        change = opened
        TenantAccessRequest.new(tenant: fleet, operation: "unegress", params: { id: change.files.first.dig("tenant_access", "state", "egress", 0, "id") }).submit!(actor: operator)
        propose
        expect(change.reload).to have_attributes(state: "failed", failure: "every rule in it was taken out again, so there's nothing to change", plan_again?: false, joined_from: nil)
        expect(tool_calls("git", "push")).to be_empty
        expect(add("Stripe")).not_to eq(change)
      end

      # Runs the block once, when the run is about to push.
      def before_push(&block)
        allow_any_instance_of(Runs::ProposeJob).to receive(:remote_git).and_wrap_original do |git, *args, **options|
          options[:push] && block && block.then { |once| block = nil; once.call }
          git.call(*args, **options)
        end
      end

      it "goes round again when a rule joins just as an emptied change would end" do
        change = opened
        TenantAccessRequest.new(tenant: fleet, operation: "unegress", params: { id: change.files.first.dig("tenant_access", "state", "egress", 0, "id") }).submit!(actor: operator)
        joined = false
        allow_any_instance_of(Runs::ProposeJob).to receive(:write_files).and_wrap_original do |write, *args, **options|
          write.call(*args, **options).tap { joined ||= add("Github") }
        end
        propose
        expect(change.reload).to have_attributes(state: "waiting_for_approval", failure: nil, joined_from: nil)
        expect(aliases_of(change)).to eq([ "Github" ])
        expect(Run.where(job_type: "propose").sole.state).to eq("succeeded")
      end

      it "keeps the title of a rule that joins during the push, and only that one, for the next commit" do
        change = opened
        before_push do
          add("Github")
          expect(change.reload.joined_from).to eq("operations" => [ "Allow fleet out to Stripe", "Allow fleet out to Github" ], "pushing" => "b" * 40, "base" => main_sha)
        end
        left = nil
        stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return do
          left = change.reload.joined_from
          { status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" } }
        end
        propose
        expect(left).to eq("operations" => [ "Allow fleet out to Github" ])
        expect(change.reload).to have_attributes(state: "waiting_for_approval", joined_from: nil)
        expect(tool_calls("git", "commit").map { _1["args"][2] }).to eq([ "Allow fleet out to Stripe", "Allow fleet out to Github" ])
      end

      it "takes the change's row lock before each write a joining rule could cross" do
        opened
        said = []
        watch = ActiveSupport::Notifications.subscribe("sql.active_record") { |event| said << event.payload[:sql] if event.payload[:sql].include?('"change_requests"') }
        propose
        ActiveSupport::Notifications.unsubscribe(watch)
        writes = said.each_index.select { |i| said[i].start_with?("UPDATE") && said[i].include?('"joined_from"') }
        waits = said.index { _1.start_with?("UPDATE") && _1.include?('"plan_hash"') }
        expect(writes.size).to eq(3) # about to push, pushed, and none left
        expect([ *writes.first(2), waits ].map { said[_1 - 1] }).to all(end_with("FOR UPDATE"))
      end

      it "prepares a rule that joins a change refused before it ever waited, on the main it was made from" do
        change = opened
        change.update_columns(state: "failed", pr_number: 42, replan_head_sha: "b" * 40, head_sha: nil, base_sha: nil, joined_from: nil) # as a retire's, from before
        answer("fetch_head", "b" * 40)
        answer("parent", "d" * 40)
        answer("next_head", "c" * 40)
        expect(add("Github")).to eq(change)
        expect(change.reload.head_sha).to eq("b" * 40)
        propose
        expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "c" * 40, base_sha: "d" * 40)
      end

      it "puts no plan up for a change that ended meanwhile" do
        change = opened
        during_plans(-> { change.reload.failed!(from: "proposing", message: "Interrupted") })
        propose
        expect(change.reload).to have_attributes(state: "failed", failure: "Interrupted", plan_hash: nil, replan?: true)
      end
    end

    def joined_again(change)
      form = TenantAccessRequest.new(tenant: fleet, operation: "egress", params: { aliases: [ "Github" ], ports: "443", protocol: "TCP" })
      expect(form.submit!(actor: operator)).to eq(change), form.errors.full_messages.to_sentence
      change
    end
  end

  it "refuses a deletion of a file main doesn't have" do
    change = ChangeRequest.propose!(root: "network", title: "Remove", kind: "access", actor: operator,
                                    files: [ { "delete" => "tf-config/projects/network/access_fleet.tf" } ])
    Runs::ProposeJob.perform_now(Run.find_by!(job_type: "propose").id)
    expect(change.reload).to have_attributes(state: "failed", failure: "tf-config/projects/network/access_fleet.tf isn't on main: nothing to delete")
  end

  it "validates an access change's project and files" do
    bad = ChangeRequest.new(root: "legacy/fleet", title: "x", kind: "access", files: [ { "access" => { "name" => "fleet", "state" => state } } ])
    expect(bad.tap(&:validate).errors[:root]).to be_present
    wrong = ChangeRequest.new(root: "network", title: "x", kind: "access", files: [ { "delete" => "tf-config/projects/fleet/instance_fleet.tf" } ])
    expect(wrong.tap(&:validate).errors[:files]).to eq([ "can delete only access files" ])
    shape = ChangeRequest.new(root: "network", title: "x", kind: "access", files: [ { "access" => { "name" => "fleet", "state" => state } }, { "access" => { "name" => "web", "state" => state } } ])
    expect(shape.tap(&:validate).errors[:files]).to eq([ "must be one access file, or its deletion, for an access change" ])
  end
end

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
    expect(propose.().failure).to eq("the plan also changes module.tenant[\"fleet\"].opnsense_firewall_filter.web[\"80\"], outside the access files: apply main's network project " \
                                     "first (tf-config/bin/tf network), then Plan again; nothing was changed")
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
                                                   "tenant_baseline" => { "value" => { "fleet_agent" => { "net" => "10.27.0.5", "port" => 443, "protocol" => "TCP" } } } }))
    old = NetworkSetting.create!(management: {}, baseline: {}, read_at: 1.day.ago)
    ChangeRequest.propose!(root: "network", title: "Expose postgres on fleet", kind: "access", actor: operator, files: [ { "access" => { "name" => "fleet", "state" => state } } ])
    Runs::ProposeJob.perform_now(Run.find_by!(job_type: "propose").id)
    expect(NetworkSetting.sole).to have_attributes(id: old.id, management: {}) # the pull request's head: not recorded

    plan = Runs.start!(job_type: "plan", parameters: { root: "network" }, actor: operator)
    Runs::PlanJob.perform_now(plan.id)
    expect(NetworkSetting.sole).to have_attributes(management: { "legacy_protected" => { "interface" => "lan", "net" => "10.27.0.0/24" } },
                                                   baseline: { "fleet_agent" => { "net" => "10.27.0.5", "port" => "443", "protocol" => "TCP" } }, run_id: plan.id)
    expect(NetworkSetting.record!(Runs::TerraformPlan.new({ "variables" => { "tenant_management" => { "value" => [] } } }))).to have_attributes(management: {}, baseline: {}, run_id: nil)
  end

  describe "a rule that joins the open change (ACCESS-V3)" do
    let!(:fleet) { Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, dns_name: "fleet-vm.hostilecity.net") }
    let(:pull) { { head: { ref: "", repo: { full_name: "hostilecity/op-works" } }, base: { ref: "main" }, state: "open", merged: false, html_url: "https://github.com/hostilecity/op-works/pull/42" } }

    def joined
      change = ChangeRequest.propose!(root: "network", title: "Expose postgres on fleet", kind: "access", actor: operator, files: [ { "access" => { "name" => "fleet", "state" => state } } ])
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "b" * 40, base_sha: main_sha, joined_from: nil)
      @before = change.attributes.slice("files", "title", "plan_run_id", "plan_hash", "head_sha", "base_sha")
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: pull.deep_merge(head: { ref: change.branch }).to_json)
      form = AccessRequest.new(instance: fleet, operation: "expose", params: { name: "web", ports: "443", protocol: "TCP" })
      expect(form.submit!(actor: operator)).to eq(change), form.errors.full_messages.to_sentence
      expect(change.reload).to have_attributes(state: "proposing", title: "Expose postgres on fleet; expose web on fleet")
      expect(change.joined_from).to include("title" => "Expose postgres on fleet", "head_sha" => "b" * 40, "operation_title" => "Expose web on fleet")
      expect(change.files.first.dig("access", "state", "exposures").keys).to contain_exactly("postgres", "web")
      expect(AuditEvent.where(action: Audit::Actions::CHANGE_JOINED).sole.changeset).to include("operation" => "expose")
      FileUtils.rm_f(fake.join("calls"))
      change
    end

    def propose = Runs::ProposeJob.perform_now(Run.where(job_type: "propose").order(:id).last.id)

    it "pushes the new file as a commit on the change's branch, updates its pull request, and plans the head again" do
      change = joined
      answer("fetch_head", "b" * 40)
      answer("next_head", "e" * 40)
      update = stub_request(:patch, "https://api.github.com/repos/hostilecity/op-works/pulls/42")
               .with { |r| JSON.parse(r.body).then { _1["title"] == change.title && _1["body"].include?("access_fleet.tf") } }.to_return(status: 200, body: "{}")
      propose
      expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "e" * 40, base_sha: main_sha, pr_number: 42, joined_from: nil)
      expect(update).to have_been_requested
      expect(tool_calls("git").map { _1["args"].first(2) }).to include([ "fetch", "--depth" ], [ "checkout", "-B" ], [ "commit", "-m" ], [ "push", "origin" ])
      expect(tool_calls("git", "checkout").sole["args"]).to eq([ "checkout", "-B", change.branch, "b" * 40 ])
      expect(tool_calls("git", "commit").sole["args"][2]).to eq("Expose web on fleet")
    end

    it "puts the change back as it was, waiting for approval, when nothing was pushed" do
      change = joined
      answer("fetch_head", "f" * 40)
      propose
      expect(change.reload).to have_attributes(state: "waiting_for_approval", joined_from: nil, **@before,
                                               failure: "Expose web on fleet wasn't added: #{change.branch} isn't at the commit its last plan was made from (bbbbbbb): " \
                                                        "nothing was pushed. The change waits for approval as it was.")
      expect(tool_calls("git", "push")).to be_empty
      expect(Run.where(job_type: "propose").order(:id).last).to have_attributes(state: "failed")
    end

    it "keeps the pushed head when the change fails after the push" do
      change = joined
      answer("fetch_head", "b" * 40)
      answer("next_head", "e" * 40)
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: pull.deep_merge(head: { ref: change.branch }, state: "closed").to_json)
      propose
      expect(change.reload).to have_attributes(state: "failed", head_sha: "e" * 40, joined_from: nil, title: "Expose postgres on fleet; expose web on fleet",
                                               failure: "pull request #42 was closed on GitHub: reject this change and make a new one")
      expect(change.files.first.dig("access", "state", "exposures").keys).to contain_exactly("postgres", "web")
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
    shape = ChangeRequest.new(root: "network", title: "x", kind: "access", files: [ { "agent_version" => "0.2.0" } ])
    expect(shape.tap(&:validate).errors[:files]).to eq([ "must be one access file, or its deletion, for an access change" ])
  end
end

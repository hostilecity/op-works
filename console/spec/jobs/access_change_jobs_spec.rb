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

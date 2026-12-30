require "rails_helper"

# The apply job (P2-APPROVE-APPLY, FR-S.2, AC-2.4): merge the approved head once Infra CI passed, plan the merged commit
# on main, and apply only if it is the approved one. spec/jobs/main_moved_spec.rb has what holds once main has moved.
RSpec.describe Runs::ApplyJob do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let(:plan) { Runs::TerraformPlan.new(fleet_plan_with("old", "delete")) } # the change retires old
  before { plan_json(plan.instance_variable_get(:@plan)) }
  let(:change) do
    ChangeRequest.create!(root: "legacy/fleet", title: "Add stg-fleet", state: "waiting_for_approval", plan_hash: plan.fingerprint, head_sha: "b" * 40, base_sha: main_sha,
                          pr_number: 42, branch: "console/change-1", files: [ { "delete" => "tf-config/projects/fleet/instance_old.tf" } ], kind: "retire", **ChangeRequest.requested_by(operator))
  end
  let(:run) { change.apply_run }
  let!(:checks) { stub_ci(ci_passed) }
  let!(:merge) do
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
  end

  def pull_request(merged:, head: "b" * 40, sha: merge_sha)
    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: { merged:, head: { sha: head }, merge_commit_sha: sha }.to_json)
  end

  def approve = change.approve!(actor: operator, plan_hash: change.plan_hash)

  before { answer("head", merge_sha) } # main after the merge

  it "merges the approved head, plans the merge commit on main holding the state lock, applies that plan, and refreshes the instances" do
    approve
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "succeeded", commit_sha: merge_sha)
    expect(change.reload).to have_attributes(state: "applied", merge_sha:)
    expect(merge.with(body: { sha: "b" * 40, merge_method: "merge", commit_title: "Add stg-fleet (change ##{change.id})" }.to_json)).to have_been_made # no address in git (R88-5)
    terraform = tool_calls("terraform")
    expect(terraform.map { _1["args"].first }).to eq(%w[init plan show apply])
    expect(terraform[1]["args"]).to include("-lock-timeout=5m", "-out=plan.tfplan")
    expect(terraform[1]["args"]).not_to include("-lock=false")
    expect(terraform[3]["args"]).to eq(%w[apply -input=false -no-color -lock-timeout=5m -auto-approve plan.tfplan])
    expect(tool_calls("git", "clone").sole["args"]).to include("--depth", "50", "--branch", "main")
    expect(tool_calls("git", "rev-parse").map { _1["args"].last }).to eq([ "HEAD^{commit}", "#{merge_sha}^1^{commit}" ])
    expect(lines(run).join("\n")).to include("Merged pull request #42 as ccccccc.", "Applied ccccccc.")
    expect(Run.where(job_type: "plan", root: "legacy/fleet").sole.started_by_type).to eq("system")
    # Each use's own token from the GitHub App, for the infrastructure repository alone (GITHUB-APP-REPLACES-TOKEN): CI
    # read with Actions and Metadata, read only; the merge with Contents and Pull requests; the clone with Contents.
    expect(a_request(:get, %r{/actions/workflows/}).with(headers: { "Authorization" => "Bearer #{infrastructure_token('ci')}" })).to have_been_made.at_least_once
    expect(infrastructure_token_request("op-works", "actions" => "read", "metadata" => "read")).to have_been_made.at_least_once
    expect(infrastructure_token_request("op-works", "contents" => "write", "pull_requests" => "write")).to have_been_made.at_least_once
    expect(infrastructure_token_request("op-works", "contents" => "read")).to have_been_made.once
  end

  it "runs every other example here, and in the other jobs' specs, with nothing recorded (BrokenSteps)" do
    expect { ChangeStep.transaction { nil } }.to raise_error(ActiveRecord::StatementInvalid)
  end

  it "records Final checks once however often it parks, then the kind's step (CHANGE-STEPS)", :records_steps do
    stub_ci(workflows: { "infra-ci.yml" => [ [ { status: "queued" } ], ci_passed ], "console-ci.yml" => [ ci_passed ] })
    approve
    described_class.perform_now(run.id)
    expect(steps_of(change)).to eq([ "final_checks running" ])
    started = change.steps.sole.started_at
    travel_to(run.reload.parked_until)
    described_class.perform_now(run.id)
    expect(steps_of(change)).to eq([ "final_checks done", "delete_instance done" ])
    expect(change.steps.first.started_at).to eq(started)
  end

  # HOSTNAME-FIELD: days may have passed since its pull request opened.
  it "looks for a requested instance's names once more before the merge, and merges nothing when one is taken or Cloudflare can't say" do
    created = Runs::TerraformPlan.new(fleet_plan_with("stg-fleet", "create"))
    plan_json(created.instance_variable_get(:@plan))
    write = { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "dns_name" => "stg-fleet", "disk_label" => "disk0",
              "image_ovf" => "/rails/storage/images/d.ova" }
    change.update!(kind: "request", files: [ { "write" => write } ], plan_hash: created.fingerprint)
    apply = lambda do
      expect(approve).to be(true)
      described_class.perform_now(change.reload.apply_run_id)
      change.reload
    end
    lookup = %r{/dns_records\?name=stg-fleet\.example\.net\z}
    stub_request(:get, lookup).to_return({ status: 200, body: { result: [ { name: "stg-fleet.example.net", type: "A" } ] }.to_json, headers: { "Content-Type" => "application/json" } }, { status: 502 })
    expect(apply.()).to have_attributes(state: "waiting_for_approval", approved_at: nil, failure: "stg-fleet.example.net already has a DNS record in Cloudflare: remove it there, then approve it again, " \
                                                                                                 "or reject this change and choose another name. Nothing was merged")
    expect(apply.()).to have_attributes(state: "waiting_for_approval", failure: "Cloudflare didn't answer the record lookup for stg-fleet.example.net (HTTP 502): nothing was merged. Wait a moment, then approve it again")
    stub_request(:get, lookup).to_return(status: 200, body: { result: [] }.to_json, headers: { "Content-Type" => "application/json" })
    web = Instance.create!(tenant: "legacy/fleet", name: "web", address: "module.web", in_git: true, in_state: true, dns_name: "stg-fleet.example.net")
    expect(apply.()).to have_attributes(state: "waiting_for_approval", failure: "stg-fleet.example.net is web's DNS name: nothing was merged. Reject this change, then ask for it with another name")
    expect(merge).not_to have_been_made
    web.update!(dns_name: "web.example.net")
    expect(apply.()).to have_attributes(merge_sha:)
  end

  it "merges nothing when GitHub won't mint CI's token, as for an app without Actions, and says why" do
    tokens = "https://api.github.com/app/installations/#{GithubAppSupport::INFRASTRUCTURE_INSTALLATION}/access_tokens"
    stub_request(:post, tokens).with(body: hash_including("permissions" => { "actions" => "read", "metadata" => "read" }))
                               .to_return(status: 422, body: { message: "The permissions requested are not granted to this installation." }.to_json)
    approve
    described_class.perform_now(run.id)
    expect(lines(run.reload).join("\n")).to include("GitHub wouldn't mint an installation token for hostilecity/op-works (HTTP 422: The permissions requested are not granted to this installation.)")
    expect(merge).not_to have_been_requested
    expect(change.reload.merge_sha).to be_nil
  end

  # Waiting for CI (owner, 2026-12-14; review of #253): an approval given while CI runs merges once it passes, the run
  # parked between two looks, its job enqueued again rather than sleeping on a worker thread.
  def advisory_locks = ActiveRecord::Base.connection.select_value(ActiveRecord::Base.sanitize_sql([ "SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND objid::int = hashtext(?)",
                                                                                                     Tenants::Roots.lock_key("legacy/fleet") ]))

  def state_stream = Turbo::StreamsChannel.send(:stream_name_from, [ run, :state ])

  it "waits, parked, for every required workflow to start and pass, saying so live, then merges and applies as approved" do
    stub_ci(workflows: { "infra-ci.yml" => [ [], [ { status: "queued" } ], [ { status: "in_progress" } ], ci_passed ],
                         "console-ci.yml" => [ [ { status: "in_progress" } ], [ { status: "in_progress" } ], ci_passed ] })
    approve
    expect { described_class.perform_now(run.id) }
      .to have_enqueued_job(described_class).with(run.id)
      .and have_broadcasted_to(state_stream).exactly(4).times # header and change card, claimed, then "waiting for CI"
    expect(run.reload).to have_attributes(state: "running", parked_until: be_within(1.second).of(30.seconds.from_now), heartbeat_at: run.parked_until,
                                          summary: "Waiting for CI on pull request #42: Infra CI not started yet and Console CI running.")
    expect(change.reload).to have_attributes(state: "applying", apply_wait: "pending")
    seen = []
    3.times do
      seen << [ advisory_locks, RootHold.count, change.reload.waiting_for_ci? ]
      travel_to(run.reload.parked_until)
      described_class.perform_now(run.id)
    end
    expect(seen.uniq).to eq([ [ 0, 0, true ] ]) # no Terraform lock and no hold while it waits
    expect(run.reload).to have_attributes(state: "succeeded", ci_wait: nil, parked_until: nil)
    expect(run.summary).not_to include("Waiting") # the plan's, once merged
    expect(change.reload).to have_attributes(state: "applied", merge_sha:)
    expect(lines(run).grep(/Waiting for CI/)).to eq([ "Waiting for CI on pull request #42: Infra CI not started yet and Console CI running.",
                                                      "Waiting for CI on pull request #42: Infra CI running and Console CI running.",
                                                      "Waiting for CI on pull request #42: Infra CI running." ]) # once for each change, not each look
    expect(lines(run)).to include("Merged pull request #42 as ccccccc.")
  end

  it "merges nothing when CI fails, is cancelled, or doesn't start, finish or answer in time: the change waits for a new approval, saying why" do
    stub_ci(workflows: { "infra-ci.yml" => [ [ { status: "completed", conclusion: "failure" } ] ], "console-ci.yml" => [ [ { status: "in_progress" } ] ] })
    approve
    described_class.perform_now(run.id) # a failure is said at once, whatever else still runs
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused")
    expect(change.reload).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil, approved_by_label: nil, merge_sha: nil)
    failed = "Infra CI failed on pull request #42: nothing was merged. Its log on GitHub says why. " \
             "The change waits for your approval again: re-run it in GitHub if it was a flake and approve again once it passes, or reject the change."
    expect(lines(run).last).to eq("Failed: #{failed}")
    expect(change.failure).to eq(failed) # its page says why it waits again

    stub_ci([ { status: "completed", conclusion: "failure" } ])
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(lines(change.apply_run).last).to start_with("Failed: Infra CI and Console CI failed on pull request #42: nothing was merged. Their logs on GitHub say why.")

    stub_ci([ { status: "completed", conclusion: "cancelled" } ], workflows: { "infra-ci.yml" => [ ci_passed ] })
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(lines(change.apply_run).last).to eq("Failed: Console CI was cancelled on pull request #42: nothing was merged. Re-run it in GitHub, then approve the change again once it has passed.")

    stub_ci([ { status: "in_progress" } ], workflows: { "infra-ci.yml" => [ ci_passed ] })
    approve
    expect(until_unparked(described_class, change.reload.apply_run)).to eq(60)
    expect(lines(change.apply_run).last).to eq("Failed: Console CI hasn't finished on pull request #42 after 30 minutes: nothing was merged. " \
                                               "The change waits for your approval again: approve again once it has passed.")
    expect(change.apply_run.reload).to have_attributes(summary: nil, ci_wait: nil)
    expect(change.reload.state).to eq("waiting_for_approval")

    stub_ci([])
    pull_request(merged: false) # GitHub hasn't said it conflicts: the wait goes on
    approve
    expect(until_unparked(described_class, change.reload.apply_run)).to eq(20)
    expect(lines(change.apply_run).last).to eq("Failed: CI hasn't started on pull request #42 after 10 minutes: nothing was merged. " \
                                               "The change waits for your approval again: check in GitHub that Infra CI and Console CI run on it, then approve again once they have passed.")

    stub_request(:get, %r{/actions/workflows/infra-ci.yml/runs}).to_return(status: 502)
    approve
    expect(until_unparked(described_class, change.reload.apply_run)).to eq(60)
    expect(lines(change.apply_run).grep(/Couldn't read CI/)).to eq([ "Couldn't read CI on pull request #42 (GitHub wouldn't read the checks on bbbbbbb (HTTP 502)): trying again." ])
    expect(lines(change.apply_run).last).to eq("Failed: CI on pull request #42 couldn't be read for 30 minutes (GitHub wouldn't read the checks on bbbbbbb (HTTP 502)): nothing was merged. " \
                                               "The change waits for your approval again: approve again once GitHub answers.")
    expect(fake.join("calls")).not_to exist
    expect(merge).not_to have_been_made
  end

  # A pull request that conflicts with main never runs CI and never merges (#267, CHANGE-PR-CLEANUP): the change fails
  # for good, its approval cleared so Plan again isn't offered, and a worker run closes the pull request.
  it "fails the change for good when its pull request conflicts with main, waiting for CI or refused the merge, and closes the pull request" do
    conflicted = lambda do
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42")
        .to_return(status: 200, body: { merged: false, state: "open", mergeable: false, mergeable_state: "dirty", head: { sha: "b" * 40 } }.to_json)
    end
    said = "pull request #42 conflicts with main, which changed since it was opened, so it can never merge: nothing was merged. The console closes it; make the change again."
    stub_ci([])
    conflicted.()
    approve
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused")
    expect(change.reload).to have_attributes(state: "failed", failure: said, approved_at: nil, approved_plan_hash: nil, plan_again?: false, pull_live?: false)
    expect(Run.where(job_type: "pull_close").sole.parameters).to eq("change_request" => change.id)

    change.update_columns(state: "waiting_for_approval", failure: nil)
    stub_ci(ci_passed)
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 405, body: { message: "Pull Request is not mergeable" }.to_json)
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(change.reload).to have_attributes(state: "failed", failure: said, approved_at: nil)

    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 502) # unread: refused as before, waiting again
    stub_request(:get, %r{/repos/hostilecity/op-works/pulls/42\z}).to_return({ status: 200, body: { merged: false, head: { sha: "b" * 40 } }.to_json }, { status: 502 })
    change.update_columns(state: "waiting_for_approval", failure: nil)
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", failure: start_with("GitHub refused to merge pull request #42 (HTTP 405"))
  end

  it "tries GitHub again while it waits, and merges once it answers that CI passed" do
    stub_request(:get, %r{/actions/workflows/infra-ci.yml/runs}).to_return({ status: 502 }, { status: 200, body: { total_count: 1, workflow_runs: [ { status: "completed", conclusion: "success", head_sha: "b" * 40, event: "pull_request", head_branch: "console/change-1", head_repository: { full_name: "hostilecity/op-works" } } ] }.to_json })
    approve
    expect(until_unparked(described_class, run)).to eq(1)
    expect(change.reload).to have_attributes(state: "applied", merge_sha:)
  end

  it "merges once a newer CI run on the same commit passed, whatever the one before it said" do
    failed = { status: "completed", conclusion: "failure", run_number: 9 }
    stub_ci([ failed ])
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", failure: start_with("Infra CI and Console CI failed on pull request #42"))

    stub_ci([ { status: "in_progress", run_number: 10 }, failed ], [ { status: "completed", conclusion: "success", run_number: 10 }, failed ])
    approve
    expect(until_unparked(described_class, change.reload.apply_run)).to eq(1)
    expect(change.reload).to have_attributes(state: "applied", merge_sha:)
  end

  it "refuses the merge when CI runs again by then (a re-run started just after it passed), or GitHub won't merge" do
    stub_ci(ci_passed, [ { status: "in_progress" } ])
    approve
    described_class.perform_now(run.id)
    expect(lines(run).last).to eq("Failed: CI hasn't passed on pull request #42 yet: nothing was merged. The change waits for your approval again: approve again once it has passed.")

    stub_ci(ci_passed)
    pull_request(merged: false)
    [ 405, 422 ].each do |status|
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status:, body: { message: "Required status check \"Console CI\" is expected." }.to_json)
      approve
      described_class.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", merge_sha: nil, approved_plan_hash: nil)
      expect(change.failure).to eq("GitHub refused to merge pull request #42 (HTTP #{status}: Required status check \"Console CI\" is expected.): nothing was merged. " \
                                   "The change waits for your approval again: approve again once its required checks have passed.")
    end
    pull_request(merged: true, head: "9" * 40) # merged, at another head: failed, for Plan again to settle
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(change.reload).to have_attributes(state: "failed", merge_sha: nil, failure: "pull request #42 was merged at 9999999, not the approved head: Plan again settles it")
    expect(change.plan_again?).to be(true)

    change.update_columns(state: "waiting_for_approval", failure: nil)
    pull_request(merged: true) # merged at the approved head after all (an answer lost before): the apply goes on
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(change.reload).to have_attributes(state: "applied", merge_sha:)
  end

  it "refuses, unmerged, a root a move holds by the time CI passed, as soon as it does" do
    other = ChangeRequest.create!(change.attributes.slice("root", "title", "kind", "files", "requested_by_type", "requested_by_id", "requested_by_label").merge("state" => "applied", "merge_sha" => "d" * 40))
    stub_ci([ { status: "in_progress" } ], ci_passed)
    approve
    described_class.perform_now(run.id)
    RootHold.take!(other, [ "legacy/fleet" ]) # taken while CI ran: refused at the next look
    travel_to(run.reload.parked_until) { described_class.perform_now(run.id) }
    expect(change.reload).to have_attributes(state: "waiting_for_approval", merge_sha: nil)
    expect(lines(run).last).to start_with("Failed: Tenant fleet (Legacy) is held by move ##{other.id}")

    RootHold.release!(other)
    stub_ci(ci_passed)
    allow_any_instance_of(Integrations::Github).to receive(:check_states).and_wrap_original do |original, *args, **kwargs|
      original.call(*args, **kwargs).tap { RootHold.take!(other, [ "legacy/fleet" ]) } # taken just as CI passed: the check after the wait
    end
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", merge_sha: nil)
    expect(merge).not_to have_been_made
  end

  it "comes back late, its job blocked or no worker up, without being ended while the queue holds it" do
    stub_ci([ { status: "in_progress" } ], [ { status: "in_progress" } ], ci_passed)
    approve
    expect(run.queued_job_id).to be_present
    allow(Runs).to receive(:recover_interrupted!).and_wrap_original do |original, **options|
      solid_queue_job(run) unless SolidQueue::Job.table_exists? && SolidQueue::Job.exists? # the job, due, held by the queue
      original.call(**options)
    end
    expect(until_unparked(described_class, run, late: Runs::STALE_AFTER + 5.minutes)).to eq(2)
    expect(change.reload).to have_attributes(state: "applied", merge_sha:)
  end

  it "doesn't stop a deploy while parked, and stays parked if it comes back during one" do
    stub_ci([ { status: "in_progress" } ], ci_passed)
    approve
    described_class.perform_now(run.id)
    expect(run.reload).to be_parked
    expect(DeployPause.pause!(revision: "abc1234").paused).to be(true) # it has changed nothing yet
    travel_to(run.parked_until)
    expect { described_class.perform_now(run.id) }.to have_enqueued_job(described_class).with(run.id)
    expect(run.reload).to have_attributes(state: "running", parked?: true, heartbeat_at: be_within(1.second).of(RunJob::PAUSED_RETRY.from_now))
    expect(lines(run).size).to eq(1) # not looked at CI again during the deploy
    DeployPause.resume!
    travel_to(run.parked_until)
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "applied", merge_sha:)
  end

  it "waits for an earlier apply on the same root, parked or not, before its own CI, keeping the order approvals came in" do
    earlier = Run.create!(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => 0 }, root: "legacy/fleet", state: "running",
                          parked_until: 1.minute.from_now, heartbeat_at: 1.minute.from_now, **Run.starter_columns(operator))
    approve
    described_class.perform_now(run.id)
    expect(run.reload).to be_parked
    expect(change.reload.apply_wait).to eq("behind")
    expect(lines(run)).to eq([ "Waiting for #{earlier.title}, started earlier, to end first." ])
    earlier.update_columns(state: "queued", parked_until: nil, queued_job_id: SecureRandom.uuid) # an earlier one queued, its job on the way: waited for too
    travel_to(run.parked_until) { described_class.perform_now(run.id) }
    expect(run.reload).to be_parked
    earlier.update_columns(queued_job_id: nil) # never got its job: recovery's, not waited for
    travel_to(run.parked_until) { described_class.perform_now(run.id) }
    expect(change.reload).to have_attributes(state: "applied", merge_sha:)
  end

  it "stops a parked apply when its change is rejected: its job, back, does nothing" do
    stub_ci([ { status: "in_progress" } ])
    approve
    described_class.perform_now(run.id)
    expect(change.reload.rejectable_while_waiting?).to be(true)
    expect(change.reject!(actor: operator)).to be(true)
    expect(run.reload).to have_attributes(state: "cancelled", failure_reason: "rejected", parked_until: nil, ci_wait: nil, summary: nil)
    expect(lines(run).last).to eq("Stopped: #{operator.email} rejected the change while the apply waited. Nothing was merged.")
    expect(change.reload).to have_attributes(state: "rejected", ended_by_label: operator.email)
    travel_to(1.minute.from_now) { described_class.perform_now(run.id) }
    expect(run.reload.state).to eq("cancelled")
    expect(merge).not_to have_been_made

    other = ChangeRequest.create!(change.attributes.slice("root", "title", "kind", "files", "plan_hash", "head_sha", "base_sha", "branch", "requested_by_type", "requested_by_id", "requested_by_label")
                                                   .merge("pr_number" => 42, "state" => "waiting_for_approval"))
    other.approve!(actor: operator, plan_hash: other.plan_hash)
    other.apply_run.update_columns(state: "running") # its job looking at CI now, not parked
    expect(other.reload.reject!(actor: operator)).to be(false)
    expect(other.reload.state).to eq("applying")
  end

  it "applies nothing when main moved after the plan: the merged commit's plan waits for a new approval (AC)" do
    answer("parent", "e" * 40) # another commit landed on main between the plan and the merge
    approve
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "needs_approval")
    expect(change.reload).to have_attributes(state: "waiting_for_approval", merge_sha:, head_sha: merge_sha, base_sha: nil, plan_run: run, approved_plan_hash: nil)
    expect(lines(run).last).to eq("Failed: main moved after the approved plan: nothing was applied, and the new plan waits for approval")
    expect(tool_calls("terraform", "apply")).to be_empty

    # Approving the new plan applies main as it is, without merging again.
    FileUtils.rm(fake.join("calls"))
    approve
    described_class.perform_now(change.reload.apply_run_id)
    expect(change.reload.state).to eq("applied")
    expect(tool_calls("terraform", "apply").size).to eq(1)
    expect(merge).to have_been_made.once
  end

  it "applies nothing when main moved again after the merge, or after a later plan, and changed what the plan is made from" do
    answer("diff", "tf-config/modules/vm/main.tf")
    answer("head", "f" * 40)
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "f" * 40)
    approve
    answer("head", "9" * 40)
    described_class.perform_now(change.reload.apply_run_id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "9" * 40)
    expect(tool_calls("terraform", "apply")).to be_empty
  end

  it "applies nothing when the merged commit's plan isn't the approved one" do
    json = fleet_plan_with("old", "delete")
    json["resource_changes"] << { "address" => "module.fleet.vsphere_virtual_machine.this", "module_address" => "module.fleet", "mode" => "managed",
                                  "type" => "vsphere_virtual_machine", "change" => { "actions" => [ "update" ], "before" => { "num_cpus" => 1 }, "after" => { "num_cpus" => 8 } } }
    plan_json(json)
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", plan_hash: Runs::TerraformPlan.new(json).fingerprint)
    expect(lines(run).last).to include("the merged commit's plan isn't the approved one")
    expect(change).to be_untouched
    expect(tool_calls("terraform", "apply")).to be_empty
  end

  it "fails the change, leaving it merged for Plan again, when GitHub refuses the merge or the apply fails" do
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 409, body: { message: "Head branch was modified" }.to_json)
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "failed", merge_sha: nil, failure: "the pull request's head moved after the approval: nothing was merged")
    expect(change).to be_untouched

    other = ChangeRequest.create!(change.attributes.slice("root", "title", "kind", "files", "plan_hash", "head_sha", "base_sha", "branch", "requested_by_type", "requested_by_id", "requested_by_label").merge("pr_number" => 42, "state" => "waiting_for_approval"))
    merge.to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json)
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json)
    answer("apply_fails", "")
    other.approve!(actor: operator, plan_hash: other.plan_hash)
    described_class.perform_now(other.apply_run_id)
    expect(other.reload).to have_attributes(state: "failed", merge_sha:, failure: include("exited with status 1"))
    expect(other.apply_run.failure_reason).to eq("exit_status")
    expect(other.touched_at).to be_present # recorded before terraform apply started, so also when it fails
  end

  it "refuses a plan that destroys a protected instance, applying nothing" do
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, protected: true)
    json = fleet_plan_with("old", "delete")
    json["resource_changes"] << { "address" => "module.sandbox.vsphere_virtual_machine.this", "module_address" => "module.sandbox", "mode" => "managed",
                                  "type" => "vsphere_virtual_machine", "change" => { "actions" => [ "delete" ], "before" => {}, "after" => nil } }
    plan_json(json)
    change.update!(plan_hash: Runs::TerraformPlan.new(json).fingerprint)
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "failed", failure: include("sandbox, which is protected"))
    expect(tool_calls("terraform", "apply")).to be_empty
  end

  it "won't run without an approval" do
    change.update_columns(state: "applying", approved_plan_hash: "f" * 64)
    applying = Runs.start!(job_type: "apply", parameters: { root: "legacy/fleet", change_request: change.id }, actor: operator)
    described_class.perform_now(applying.id)
    expect(change.reload).to have_attributes(state: "failed", failure: "the change has no approval")
    expect(merge).not_to have_been_made
  end

  it "carries on when the merge's answer was lost but GitHub merged the approved head, and fails honestly when it didn't (review R88-2)" do
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_timeout
    pull_request(merged: true)
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "applied", merge_sha:)

    other = ChangeRequest.create!(change.attributes.slice("root", "title", "kind", "files", "plan_hash", "head_sha", "base_sha", "branch", "requested_by_type", "requested_by_id", "requested_by_label")
                                    .merge("pr_number" => 42, "state" => "waiting_for_approval"))
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 502, body: { message: "Bad Gateway" }.to_json)
    pull_request(merged: false, sha: nil)
    other.approve!(actor: operator, plan_hash: other.plan_hash)
    described_class.perform_now(other.apply_run_id)
    expect(other.reload).to have_attributes(state: "failed", merge_sha: nil, failure: "GitHub wouldn't merge pull request #42 (HTTP 502: Bad Gateway)")
    expect(other.plan_again?).to be(true) # Plan again asks GitHub once more
    pull_request(merged: true, head: "9" * 40) # merged, but not at the approved head
    expect { Integrations::Github.new(repository: "hostilecity/op-works", token: infrastructure_token("pull_read")).merged_commit(42, head: "b" * 40) }.not_to raise_error
  end

  it "keeps a successful apply successful when the refresh can't start (review R88-8)" do
    allow(Runs).to receive(:refresh_plans!).and_raise(ActiveRecord::ConnectionTimeoutError)
    approve
    described_class.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
    expect(change.reload.state).to eq("applied")
    expect(lines(run).last).to include("Couldn't start a plan to refresh the instances")
  end

  it "retires the VM's host in Fleet Security in a run of its own once the retire is applied, or says to do it by hand (ADR 0015)" do
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "applied", fleet_state: "unchecked", fleet_note: include("Fleet Security isn't set up in Settings, Integrations, so the console couldn't retire"))
    expect(Run.where(job_type: "fleet_retire")).to be_empty

    Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan", dashboard_url: "https://fleet.example.com" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }
    change.update_columns(state: "applying", fleet_state: nil, fleet_note: nil, merge_sha: nil)
    run.update_columns(state: "queued")
    described_class.perform_now(run.id)
    retire = Run.find_by!(job_type: "fleet_retire")
    expect(change.reload).to have_attributes(state: "applied", fleet_state: "retiring", fleet_run: retire)
    expect(retire).to have_attributes(parameters: { "tenant" => "legacy/fleet", "change_request" => change.id }, started_by_id: operator.id)
    expect(lines(run).last).to eq("Retiring old's host in Fleet Security in a run of its own.")
  end

  it "ends the move of its data that never finished, with it (MOUNT-MOVE)" do
    move = ChangeRequest.new(id: change.id - 1, root: "legacy/fleet", title: "Move", kind: "services", state: "failed", merge_sha: "d" * 40, merged_at: 1.day.ago, target_path: Generated::ServicesFile.path_for("legacy/fleet", "old"),
                             files: [ { "services" => { "name" => "old", "services" => {}, "move" => { "service" => "postgres", "input" => "data_volume", "from" => nil, "to" => "data" } } } ], **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
    approve
    described_class.perform_now(run.id)
    expect(change.reload).to be_applied
    expect(move.reload).to have_attributes(state: "superseded", superseded_by: change)
  end

  it "says when a retired VM in a tenant held some of its tenant's egress (review of #230)" do
    new_tenant!("fleet", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "ready", interface_identifier: "opt9")
    Instance.create!(tenant: "legacy/fleet", name: "old", address: "module.old", in_git: true, in_state: true, network: "tenant")
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator),
                          files: [ { "access" => { "name" => "old", "state" => { "network" => "tenant", "tenant" => "fleet", "host" => "old-vm.hostilecity.net", "exposures" => {}, "grants" => [],
                                                                                 "egress" => [ { "id" => "e000001", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] } } } ])
    approve
    described_class.perform_now(run.id)
    expect(lines(run)).to include("Tenant fleet loses egress to smtp_relay on 587/tcp when old's access file is removed: add it on another of its instances once that's applied.")
  end

  it "ends maintenance on a retired instance's own tunnel (INSTANCE-MAINTENANCE)" do
    old = Instance.create!(tenant: "legacy/fleet", name: "old", address: "module.old", in_git: true, in_state: true)
    web = Instance.create!(tenant: "legacy/fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true)
    Maintenance.create!(instance: web, on: true, tunnels: [ old.id ])
    approve
    described_class.perform_now(run.id)
    expect(Maintenance.sole).to have_attributes(on: false, tunnels: [])
    expect(AuditEvent.where(action: "maintenance.ended").sole).to have_attributes(target_id: web.id, changeset: { "tunnel" => "old", "why" => "the tunnel was removed" })
  end

  it "keeps a successful retire applied when its Fleet Security run can't start" do
    allow_any_instance_of(ChangeRequest).to receive(:retire_fleet_host!).and_raise(ActiveRecord::ConnectionTimeoutError)
    approve
    described_class.perform_now(run.id)
    expect(run.reload.state).to eq("succeeded")
    expect(change.reload.state).to eq("applied")
    expect(lines(run).last).to eq("Couldn't start retiring the host in Fleet Security (ConnectionTimeoutError); the change's page offers it again.")
  end

  it "applies a requested VM with no fleet agent token anywhere: the agent is a service now (FLEET-AGENT-SERVICE)" do
    change.update!(kind: "request", files: [ { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
                                           "image_ovf" => "/rails/storage/images/d.ova" } } ])
    requested = fleet_plan_with("stg-fleet", "create")
    plan_json(requested)
    change.update!(plan_hash: Runs::TerraformPlan.new(requested).fingerprint)
    # A retired VM's row, of the same name: the new VM's now, so it takes whether the new one grows its disk (VM-ONE-SHAPE).
    old = Instance.create!(tenant: "legacy/fleet", name: "stg-fleet", address: "module.stg-fleet", removed_at: 1.day.ago, guest_grows_disk: true)
    # And it never starts in the maintenance that one was in (INSTANCE-MAINTENANCE).
    tunnel = Instance.create!(tenant: "legacy/fleet", name: "tunnel-1", address: "module.tunnel-1", in_git: true, in_state: true)
    InstanceService.create!(tenant: "legacy/fleet", name: "tunnel-1", state: "generated", commit_sha: "a" * 40, synced_at: Time.current, services: { "cloudflare_tunnel" => { "routes" => [] } })
    Maintenance.create!(instance: old, on: true, tunnels: [ tunnel.id ])
    travel_to(25.hours.from_now) { approve } # no token, so no deadline
    described_class.perform_now(run.id)
    expect(Run.where(job_type: "maintenance").sole).to have_attributes(started_by_type: "system", parameters: { "tenant" => "legacy/fleet", "instance" => "tunnel-1", "app" => "stg-fleet", "turn" => "off" })
    expect(lines(run)).to include("Turning off maintenance for stg-fleet, which an earlier instance of the name was in.")
    expect(change.reload).to have_attributes(state: "applied", guest_grows_disk: false)
    expect(old.reload.guest_grows_disk).to be(false)
    expect(tool_calls("terraform", "apply").sole["env"].keys.grep(/fleet/i)).to be_empty
  end

  it "keeps an apply applied when what it does about maintenance fails" do
    allow(Maintenance).to receive(:tunnel_gone!).and_raise(ActiveRecord::ConnectionTimeoutError)
    Instance.create!(tenant: "legacy/fleet", name: "old", address: "module.old", in_git: true, in_state: true)
    approve
    described_class.perform_now(run.id)
    expect(change.reload.state).to eq("applied")
    expect(lines(run)).to include("Couldn't end maintenance for old (ConnectionTimeoutError): its page says what its tunnels show.")
  end

  # SERVICES-MARKETPLACE: a request with services records what its approval covers of them (its services file and the
  # ansible/ tree at the merge), then installs them once the VM is created, in a run of its own, in a tenant's root.
  describe "a request with services" do
    let(:change) do
      write = { "name" => "stg-fleet", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net",
                "disk_label" => "disk0", "fleet_agent" => false, "image_ovf" => "/rails/storage/images/d.ova" }
      ChangeRequest.create!(root: "fleet", title: "Request stg-fleet", state: "waiting_for_approval", plan_hash: requested_plan.fingerprint, head_sha: "b" * 40, base_sha: main_sha,
                            pr_number: 42, branch: "console/change-1", kind: "request", **ChangeRequest.requested_by(operator),
                            files: [ { "write" => write }, { "services" => { "name" => "stg-fleet", "services" => { "docker" => {} } } } ])
    end
    let(:requested_plan) { Runs::TerraformPlan.new(fleet_plan_with("stg-fleet", "create")) }

    before do
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
      new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true)
      plan_json(requested_plan.instance_variable_get(:@plan))
    end

    # Nothing else logs in to an instance with no volumes and no services that day (the owner's first rename, 2026-12-23).
    it "measures the new instance's disks after its other runs, with or without services, and keeps the apply when it can't" do
      change.update_columns(files: [ change.files.first ]) # no services, and no volumes
      approve
      fake.join("files/tf-config/tenants/fleet").mkpath
      described_class.perform_now(run.id)
      expect(run.reload.state).to eq("succeeded")
      check = Run.find_by!(job_type: "size_check")
      expect(check).to have_attributes(parameters: { "tenant" => "fleet", "instance" => "stg-fleet" }, started_by_type: "system")
      expect(Run.where(job_type: %w[service_install volumes])).to be_empty
      expect(lines(run)).to include("Measuring stg-fleet's disks, in a run of its own.")

      check.update_columns(state: "succeeded")
      allow(Runs).to receive(:check_sizes!).and_raise(ActiveRecord::ConnectionTimeoutError)
      change.update_columns(state: "applying", merge_sha: nil)
      run.update_columns(state: "queued")
      described_class.perform_now(run.id)
      expect(run.reload.state).to eq("succeeded")
      expect(lines(run)).to include("Couldn't start the measuring of stg-fleet's disks (ConnectionTimeoutError): the daily check does it.")
    end

    it "measures for a request alone: every other change's instance was there before, and has its daily check" do
      started = ChangeRequest::KINDS.select do |kind|
        change.assign_attributes(kind:, state: "applied")
        described_class.new.send(:measure_disks, change, instance_double(RunLog, console: nil))
        Run.where(job_type: "size_check").delete_all.positive?
      end
      expect(started).to eq([ "request" ])
      change.assign_attributes(kind: "request", state: "failed")
      described_class.new.send(:measure_disks, change, nil)
      expect(Run.where(job_type: "size_check")).to be_empty
    end

    it "takes its turn after the services install" do
      approve
      fake.join("files/tf-config/tenants/fleet").mkpath
      described_class.perform_now(run.id)
      install, check = %w[service_install size_check].map { Run.find_by!(job_type: _1) }
      expect(check.id).to be > install.id
      keys = [ [ Runs::ServiceInstallJob, install ], [ Runs::SizeCheckJob, check ] ].map { |job, of| job.new(of.id).concurrency_key.split("/").last }
      expect(keys.uniq.size).to eq(1)
    end

    # CONSOLE-SSH-KEY: it is in the user data, so the plan made with another isn't the one approved.
    it "makes nothing with a key replaced after the approval: the plan with the new one waits for a new approval" do
      change.update_columns(console_key: console_key)
      Instance.create!(tenant: "fleet", name: "stg-fleet", address: "module.stg-fleet", in_git: true, in_state: true, removed_at: 1.day.ago)
      approve
      vm_access!(:second)
      root = fake.join("files/tf-config/tenants/fleet").tap(&:mkpath)
      root.join("variables.tf").write("variable \"admin_ssh_public_keys\" {\n  type = list(string)\n}\n")
      json = requested_plan.instance_variable_get(:@plan)
      made = json["resource_changes"].find { _1["address"] == "module.stg-fleet.vsphere_virtual_machine.this" }
      made["change"]["after"] = made.dig("change", "after").to_h.merge("extra_config" => { "guestinfo.userdata" => "another" })
      plan_json(json)
      root.join("instance_stg-fleet.services.yml").write("docker: {}\n")
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "needs_approval")
      expect(lines(run).last).to include("the console's SSH key was replaced after the approval: nothing was applied, and the new plan waits for approval")
      expect(tool_calls("terraform", "apply")).to be_empty
      expect(tool_calls("terraform", "plan").sole["args"].join).to include(public_key(:second))
      expect(change.reload).to have_attributes(state: "waiting_for_approval", console_key: console_key(:second))

      change.approve!(actor: operator, plan_hash: change.plan_hash)
      described_class.perform_now(change.reload.apply_run.id)
      expect(change.reload.state).to eq("applied")
      # The plan that was approved and the one applied, with the same list.
      expect(tool_calls("terraform", "plan").map { _1["args"].grep(/admin_ssh_public_keys/) }.uniq.sole.sole).to include(public_key(:second))
      expect(Instance.find_by!(name: "stg-fleet").console_key).to eq(console_key(:second))
    end

    it "asks again for a replaced key even when git lists both, which leaves the plan the same: its page named the old one" do
      change.update_columns(console_key: console_key)
      approve
      vm_access!(:second)
      root = fake.join("files/tf-config/tenants/fleet").tap(&:mkpath)
      root.join("instance_stg-fleet.services.yml").write("docker: {}\n")
      described_class.perform_now(run.id)
      expect(lines(run).last).to include("the console's SSH key was replaced after the approval")
      expect(tool_calls("terraform", "apply")).to be_empty
      expect(change.reload).to have_attributes(state: "waiting_for_approval", console_key: console_key(:second)) # which its page shows
    end

    it "keeps the key an instance was made with when a later plan no longer makes it" do
      change.update_columns(console_key: console_key)
      json = requested_plan.instance_variable_get(:@plan)
      json["resource_changes"].find { _1["address"] == "module.stg-fleet.vsphere_virtual_machine.this" }["change"]["actions"] = [ "no-op" ]
      plan_json(json)
      change.update_columns(plan_hash: Runs::TerraformPlan.new(json).fingerprint)
      vm_access!(:second)
      approve
      fake.join("files/tf-config/tenants/fleet").mkpath
      described_class.perform_now(run.id)
      expect(change.reload.state).to eq("applied"), lines(run).last
      expect(change.console_key).to eq(console_key)
    end

    it "records the approved services file and roles, starts their install once applied, and keeps the apply when it can't" do
      approve
      # main, as the merge left it: the tenant's root with the VM's services file; git answers main's head for ansible/'s tree.
      fake.join("files/tf-config/tenants/fleet").mkpath
      fake.join("files/tf-config/tenants/fleet/instance_stg-fleet.services.yml").write("docker: {}\n")
      described_class.perform_now(run.id)
      expect(run.reload.state).to eq("succeeded")
      expect(change.reload).to have_attributes(state: "applied", services_plan_hash: Runs::ServicesPlan.for("docker: {}\n", merge_sha, nil).fingerprint)
      install = Run.find_by!(job_type: "service_install")
      expect(install).to have_attributes(parameters: { "tenant" => "fleet", "change_request" => change.id }, started_by_type: "system")
      expect(lines(run)).to include("Installing stg-fleet's services with Ansible, in a run of its own.")

      allow(Runs).to receive(:install_services!).and_raise(ActiveRecord::ConnectionTimeoutError)
      change.update_columns(state: "applying", merge_sha: nil)
      run.update_columns(state: "queued")
      described_class.perform_now(run.id)
      expect(run.reload.state).to eq("succeeded")
      expect(lines(run)).to include("Couldn't start the install of stg-fleet's services (ConnectionTimeoutError); Retry on its Services tab starts it.")
    end
  end

  # A setting changed by hand between the approval and the merged commit's plan, which then puts it back with the VM off.
  describe "a power-off nobody was asked about" do
    def grow(**was) = plan_of(planned("module.web.vsphere_virtual_machine.this", "update", before: old_vm("web", disk: 20, **was), after: old_vm("web", disk: 40)))

    def json(plan) = plan.instance_variable_get(:@plan)

    let(:plan) { grow }
    let(:change) do
      write = { "name" => "web", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0" }
      ChangeRequest.create!(root: "legacy/fleet", title: "Grow web", state: "waiting_for_approval", plan_hash: plan.fingerprint, head_sha: "b" * 40, base_sha: main_sha, pr_number: 42, branch: "console/change-1",
                            files: [ { "write" => write } ], kind: "resize", **ChangeRequest.requested_by(operator))
    end

    def waits(why)
      expect(tool_calls("terraform", "apply")).to be_empty
      expect(change.reload).to have_attributes(state: "waiting_for_approval", needs_power_off: true)
      expect(lines(run).last).to eq("Failed: #{why}: nothing was applied, and the new plan waits for approval")
    end

    it "waits for a new approval, which asks, when its CPU or memory was changed" do
      [ { cpus: 1 }, { memory: 2048 } ].each do |was|
        change.update!(state: "waiting_for_approval", merge_sha: nil, plan_hash: plan.fingerprint, head_sha: "b" * 40, base_sha: main_sha, needs_power_off: false)
        plan_json(json(grow(**was)))
        approve
        described_class.perform_now(change.apply_run_id)
        waits("the merged commit's plan isn't the approved one, and the plan would power off web, which the approval didn't ask about")
      end
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(false)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true)).to be(true)
      described_class.perform_now(change.apply_run_id)
      expect(change.reload.state).to eq("applied")
    end

    it "waits even if the fingerprint said it was the same plan" do
      plan_json(json(grow(cpus: 1)))
      allow_any_instance_of(Runs::TerraformPlan).to receive(:approved_as?).and_return(true)
      approve
      described_class.perform_now(run.id)
      waits("the plan would power off web, which the approval didn't ask about")
    end

    # One approved before the console refused it.
    it "neither merges nor applies a resize of the console's own instance" do
      change.update!(needs_power_off: true)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true)).to be(true)
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      described_class.perform_now(run.id)
      expect(change.reload).to have_attributes(state: "failed", merge_sha: nil, failure: "web runs the console: a resize would power it off mid-apply. Nothing was applied")
      expect(fake.join("calls")).not_to exist
    end

    it "waits for a setting only the provider's source says restarts it" do
      plan_json(json(grow(firmware: "efi")))
      approve
      described_class.perform_now(run.id)
      waits("the merged commit's plan isn't the approved one, and the plan would power off web, which the approval didn't ask about")
    end

    it "counts only for the instances the approval named" do
      both = ->(memory) { plan_of(*{ "web" => 2048, "db" => memory }.map { |name, was| planned("module.#{name}.vsphere_virtual_machine.this", "update", before: old_vm(name, memory: was), after: old_vm(name)) }) }
      asked = both.(4096)
      change.update!(plan_hash: asked.fingerprint, needs_power_off: true, plan_summary: { "plan_hash" => asked.fingerprint, "power_off" => %w[web] })
      allow_any_instance_of(Runs::TerraformPlan).to receive(:approved_as?).and_return(true)
      yes = -> { change.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true) && described_class.perform_now(change.apply_run_id) }
      plan_json(json(both.(2048)))
      yes.call
      waits("the plan would power off db, which the approval didn't ask about")
      expect(ChangePage.new(change).power_off_names).to eq(%w[web db]) # what it asks now
      yes.call
      expect(change.reload.state).to eq("applied")
    end

    # INSTANCE-POWER: Terraform's provider turns on every VM it changes.
    describe "of an instance that is off" do
      let(:plan) { grow(power: "off") }

      before { Instance.create!(tenant: "legacy/fleet", name: "web", address: "module.web", in_git: true, in_state: true, power_state: "off") }

      def apply!
        approve
        described_class.perform_now(change.reload.apply_run_id)
        change.reload
      end

      def again = Run.where(job_type: "power").order(:id)

      it "is stopped again after it, behind the runs that need it up" do
        expect(apply!.state).to eq("applied")
        expect(again.sole).to have_attributes(root: "legacy/fleet", started_by_type: "system", parameters: { "tenant" => "legacy/fleet", "instance" => "web", "turn" => "off", "change_request" => change.id })
        expect(again.sole.id).to be > Run.where(job_type: "system_disk").maximum(:id)
        expect(lines(run)).to include("web was off before this: it is stopped again, in a run of its own.")
      end

      it "is stopped again when the apply failed, as it may have been turned on, and not when nothing was applied" do
        allow_any_instance_of(described_class).to receive(:apply_roots).and_raise(Runs::Failure.new("exit_status", "terraform exited with status 1"))
        expect(apply!.state).to eq("failed")
        expect(again.count).to eq(1)
        again.delete_all
        change.update_columns(state: "applying", merge_sha: nil)
        run.update_columns(state: "queued")
        allow_any_instance_of(described_class).to receive(:refuse_held!).and_raise(Runs::Failure.new("refused", "held"))
        described_class.perform_now(run.id)
        expect(again.count).to eq(0)
      end

      it "says so when that can't be started" do
        allow(Runs).to receive(:start_once!).and_call_original
        allow(Runs).to receive(:start_once!).with("power", any_args).and_raise(ActiveRecord::ConnectionTimeoutError)
        expect(apply!.state).to eq("applied")
        expect(lines(run)).to include("Couldn't start stopping web again (ConnectionTimeoutError): it is tried again in a few minutes.")
        expect(Instance.find_by!(name: "web").stop_owed_for).to eq(change.id)
      end

      it "says that it waits while something else looks at its power, and finds it in whichever tenant it is" do
        new_tenant!("other", root_written: true)
        Instance.find_by!(name: "web").update!(tenant: "other")
        look = Runs.start_once!("power", tenant: "other", name: "web", actor: operator, turn: "off", look_only: true)
        apply!
        expect(lines(run)).to include("web was off before this: something else is looking at its power, so it is stopped again in a few minutes.")
        look.update_columns(state: "succeeded")
        Runs.start_owed_stops!
        expect(again.last).to have_attributes(root: "other", parameters: include("tenant" => "other", "turn" => "off", "change_request" => change.id))
      end

      it "is owed that from before the apply, so a worker killed during it leaves it to be done, and so does the next try" do
        killed = Class.new(Exception) # rubocop:disable Lint/InheritException -- a kill is no StandardError
        allow_any_instance_of(described_class).to receive(:left_off) # nothing of its code goes on
        allow_any_instance_of(described_class).to receive(:apply_roots).and_raise(killed)
        approve
        expect { described_class.perform_now(change.reload.apply_run_id) }.to raise_error(killed)
        expect(Instance.find_by!(name: "web").stop_owed_for).to eq(change.id)
        expect(Runs.start_owed_stops!).to eq(0) # its run is taken for running yet
        run.update_columns(state: "failed", failure_reason: "interrupted")
        expect(Runs.start_owed_stops!).to eq(1)
        expect(again.sole.parameters).to include("instance" => "web", "turn" => "off")
      end
    end

    # SYSTEM-DISK-GROW: the disk is looked at before anything is merged, and its filesystem grown after.
    describe "and its filesystem", :records_steps do
      let(:disk) { instance_double(Runs::SystemDiskAnsible) }
      let!(:web) { Instance.create!(tenant: "legacy/fleet", name: "web", address: "module.web", in_git: true, in_state: true, power_state: "on") }

      before { allow(Runs::SystemDiskAnsible).to receive(:new).and_return(disk) }

      def apply!
        approve
        described_class.perform_now(change.reload.apply_run_id)
        change.reload
      end

      def reading(why = nil, layout: "last") = { "layout" => layout, "unused" => 0, "why" => why }

      it "is grown in a run of its own once the disk is" do
        allow(disk).to receive(:read).and_return(reading)
        expect(apply!.state).to eq("applied")
        expect(disk).to have_received(:read).with(anything, anything, "legacy/fleet", "web").once
        follow = Run.find_by!(job_type: "system_disk")
        expect(follow).to have_attributes(parameters: { "tenant" => "legacy/fleet", "instance" => "web", "keep_swap" => true }, started_by_type: "system")
        expect(steps_of(change)).to eq([ "final_checks done", "resize_instance done", "grow_root follows" ])
        expect(change.steps.last.run).to eq(follow)
        expect(lines(run)).to include("Growing web's filesystem with Ansible, in a run of its own.")
      end

      it "stops it, with nothing merged, when it couldn't be grown" do
        allow(disk).to receive(:read).and_return(reading("partition sda2 is in the way"))
        expect(apply!).to have_attributes(state: "waiting_for_approval", merge_sha: nil, failure: "web's filesystem couldn't be grown: partition sda2 is in the way. Nothing was changed")
        expect(merge).not_to have_been_requested
        expect(tool_calls("terraform")).to be_empty
        expect(web.reload.system_disk).to include("why" => "partition sda2 is in the way")
        expect(Run.where(job_type: "system_disk")).to be_empty
      end

      it "asks again, once, when its swap turns out to be in the way, which the approval didn't say" do
        allow(disk).to receive(:read).and_return(reading(layout: "swap"))
        expect(apply!).to have_attributes(state: "waiting_for_approval", merge_sha: nil, moves_swap: true, approved_at: nil, failure: "Its swap partition becomes a swap file. Nothing was changed yet: approve it to go on")
        expect(merge).not_to have_been_requested
        expect(Run.where(job_type: "system_disk")).to be_empty
        expect(apply!.state).to eq("applied")
        expect(Run.find_by!(job_type: "system_disk").parameters).not_to have_key("keep_swap") # said, and approved
      end

      it "doesn't stop it when the instance can't be asked, or is off" do
        allow(disk).to receive(:read).and_raise(Runs::Failure.new("error", "web isn't in main's inventory"))
        expect(apply!.state).to eq("applied")
        expect(lines(run)).to include("Web isn't in main's inventory.", "Couldn't read what is on web's disk: it grows, and its filesystem's own run says whether that did.")
        expect(Run.find_by!(job_type: "system_disk").parameters).to include("keep_swap" => true) # so swap isn't moved unsaid
        web.update!(power_state: "off")
        change.update_columns(state: "applying", merge_sha: nil)
        run.update_columns(state: "queued")
        described_class.perform_now(run.id)
        expect(disk).to have_received(:read).once
        expect(lines(run)).to include("web's filesystem is already being grown, in a run from before this: try it again once that ends.")
      end

      it "gives up when the clone it looks from failed for good" do
        allow(disk).to receive(:read).and_raise(Runs::Final.new("error", "gone"))
        expect(apply!.state).not_to eq("applied")
        expect(merge).not_to have_been_requested
      end

      it "keeps the grow when that run can't be started" do
        allow(disk).to receive(:read).and_return(reading)
        allow(Runs).to receive(:grow_system_disk!).and_raise(ActiveRecord::ConnectionTimeoutError)
        expect(apply!.state).to eq("applied")
        expect(lines(run)).to include("Couldn't start growing web's filesystem (ConnectionTimeoutError): try it again from the change's page.")
      end
    end

    it "applies a grow alone, with nothing asked" do
      approve
      described_class.perform_now(run.id)
      expect(change.reload).to have_attributes(state: "applied", needs_power_off: false)
    end
  end

  # VOLUME-DISKS: an applied Add or Attach starts the volumes step on its instance, in a run of its own.
  describe "a volume change" do
    let(:plan) { Runs::TerraformPlan.new(fleet_plan_with("stg-fleet", "update")) }
    let(:change) do
      write = { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
                "disk_uuid" => true, "volumes" => [ { "name" => "data", "size_gb" => 10, "unit" => 1, "path" => "volumes/stg-fleet/data.vmdk", "create_directories" => false } ] }
      ChangeRequest.create!(root: "legacy/fleet", title: "Add volume data", state: "waiting_for_approval", plan_hash: plan.fingerprint, head_sha: "b" * 40, base_sha: main_sha,
                            pr_number: 42, branch: "console/change-1", files: [ { "write" => write } ], kind: "volume_add", needs_power_off: true, **ChangeRequest.requested_by(operator))
    end

    it "starts the volumes step once applied, and keeps the apply when it can't" do
      change.approve!(actor: operator, plan_hash: change.plan_hash, power_off: true)
      described_class.perform_now(run.id)
      expect(change.reload.state).to eq("applied")
      expect(Run.find_by!(job_type: "volumes")).to have_attributes(parameters: { "tenant" => "legacy/fleet", "instance" => "stg-fleet" }, started_by_type: "system")
      expect(lines(run)).to include("Mounting stg-fleet's volumes with Ansible, in a run of its own.")

      # That run is still queued: no second one, and the log says so (review of #359).
      change.update_columns(state: "applying", merge_sha: nil)
      run.update_columns(state: "queued")
      described_class.perform_now(run.id)
      expect(Run.where(job_type: "volumes").count).to eq(1)
      expect(lines(run)).to include("A volumes run is already on its way for stg-fleet, so no other was started: if a volume isn't mounted once it ends, Retry it from its run.")

      allow(Runs).to receive(:mount_volumes!).and_raise(ActiveRecord::ConnectionTimeoutError)
      change.update_columns(state: "applying", merge_sha: nil)
      run.update_columns(state: "queued")
      described_class.perform_now(run.id)
      expect(run.reload.state).to eq("succeeded")
      expect(lines(run)).to include("Couldn't start the volumes step on stg-fleet (ConnectionTimeoutError); retry it from its run.")
    end
  end

  # VOLUME-DISKS part 4 (owner, 2026-12-21): cloud-init mounts a requested instance's volumes at first boot, and the
  # volumes step after the apply shows in the console whether it did.
  it "starts the volumes step once a request with volumes is applied, and none for one without" do
    plan = Runs::TerraformPlan.new(fleet_plan_with("web-2", "create"))
    plan_json(plan.instance_variable_get(:@plan))
    write = { "name" => "web-2", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
              "image_ovf" => "/rails/storage/images/d.ova", "disk_uuid" => true }
    requested = lambda do |values|
      ChangeRequest.create!(root: "legacy/fleet", title: "Request web-2", state: "waiting_for_approval", plan_hash: plan.fingerprint, head_sha: "b" * 40, base_sha: main_sha,
                            pr_number: 42, branch: "console/change-1", files: [ { "write" => values } ], kind: "request", **ChangeRequest.requested_by(operator))
    end
    with = requested.(write.merge("volumes" => [ { "name" => "data", "size_gb" => 10, "unit" => 1, "path" => "volumes/web-2/data.vmdk", "create_directories" => false } ]))
    with.approve!(actor: operator, plan_hash: with.plan_hash)
    described_class.perform_now(with.apply_run.id)
    expect(with.reload.state).to eq("applied")
    expect(Run.find_by!(job_type: "volumes").parameters).to eq("tenant" => "legacy/fleet", "instance" => "web-2")
    Run.where(job_type: "volumes").delete_all
    with.update_columns(state: "rejected")
    without = requested.(write)
    without.approve!(actor: operator, plan_hash: without.plan_hash)
    answer("head", merge_sha)
    described_class.perform_now(without.apply_run.id)
    expect(without.reload.state).to eq("applied")
    expect(Run.where(job_type: "volumes")).to be_empty
  end
end

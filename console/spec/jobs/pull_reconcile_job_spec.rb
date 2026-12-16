require "rails_helper"

# The hourly sweep of the console's open pull requests (CHANGE-PR-CLEANUP): each whose change can't go on is closed,
# saying why; a live change's, another branch's and another repository's are never touched, and no branch is deleted.
RSpec.describe Runs::PullReconcileJob do
  let(:operator) { create(:operator) }
  let(:token) { "github_pat_#{'g' * 40}" }
  let(:api) { "https://api.github.com/repos/hostilecity/op-works" }
  let(:access_file) { "tf-config/projects/network/access_stg-shadetree.tf" }
  let(:access) { { "access" => { "name" => "stg-shadetree", "state" => { "network" => "tenant", "tenant" => "shadetree", "host" => "stg-shadetree.example.net", "exposures" => {}, "grants" => [], "egress" => [] } } } }

  before do
    Integration.transaction { Integration.for("github").change!(settings: { repository: "hostilecity/op-works" }, secret: token, actor: operator) }
    stub_request(:get, %r{#{api}/issues/\d+/comments\?per_page=100}).to_return(status: 200, body: "[]")
  end

  def make(state:, pr:, kind: "access", files: [ access ], root: "network", **values)
    ChangeRequest.create!(root:, title: "Change", kind:, files:, state:, pr_number: pr, **values, **ChangeRequest.requested_by(operator)).tap { _1.update!(branch: "console/change-#{_1.id}") }
  end

  def merged = { merge_sha: "d" * 40, merged_at: Time.current }

  def listed(pulls, page: 1)
    body = pulls.map { |number, ref, repo = "hostilecity/op-works"| { number:, head: { ref:, repo: { full_name: repo } }, base: { ref: "main" } } }
    stub_request(:get, "#{api}/pulls?state=open&base=main&per_page=100&page=#{page}").with(headers: { "Authorization" => "Bearer #{token}" }).to_return(status: 200, body: body.to_json)
  end

  def open_pull(number, ref)
    stub_request(:get, "#{api}/pulls/#{number}").to_return(status: 200, body: { merged: false, state: "open", head: { ref:, repo: { full_name: "hostilecity/op-works" } }, base: { ref: "main" } }.to_json)
  end

  def reconcile = Runs.reconcile_pulls!(actor: Audit::SYSTEM).tap { described_class.perform_now(_1.id) }.reload

  def comment(number) = a_request(:post, "#{api}/issues/#{number}/comments")

  it "closes #264 and #267 as they were left: change 13 refused and change 15 redone as change 16, each superseded by the next change of its file" do
    c13 = make(state: "failed", pr: 264, failure: "the plan also changes module.tenant[\"shadetree\"].opnsense_firewall_filter.web, outside the access files")
    c14 = make(state: "applied", pr: 266, **merged)
    c15 = make(state: "failed", pr: 267, approved_at: 1.hour.ago, approved_head_sha: "b" * 40, approved_plan_hash: "p" * 64, approved_by_label: "owner@example.com",
                 failure: "pull request #267 wasn't merged: close it on GitHub and make a new request")
    c16 = make(state: "applied", pr: 269, **merged)
    expect(c15.pull_live?).to be(true) # Plan again was still offered on it
    live = make(state: "waiting_for_approval", pr: 270, files: [ access.deep_merge("access" => { "name" => "web" }) ])
    replan = make(state: "failed", pr: 271, replan_head_sha: "b" * 40, files: [ access.deep_merge("access" => { "name" => "db" }) ])
    rejected = make(state: "rejected", pr: 272, files: [ access.deep_merge("access" => { "name" => "lb" }) ])
    elsewhere = make(state: "applied", pr: 280, files: [ access.deep_merge("access" => { "name" => "mail" }) ], **merged)
    own_merged = make(state: "applied", pr: 281, files: [ access.deep_merge("access" => { "name" => "api" }) ], **merged)
    gone = make(state: "rejected", pr: 290, files: [ access.deep_merge("access" => { "name" => "old" }) ]).tap(&:destroy!) # its row deleted since
    # Approved, then stopped around the merge, with a later change of its file: superseded only once GitHub lists its pull
    # request open (review of #273). Its pull request isn't listed here (merged, maybe), so it's left for Plan again.
    unknown = make(state: "failed", pr: 285, approved_at: 1.hour.ago, approved_head_sha: "b" * 40, approved_plan_hash: "p" * 64, approved_by_label: "owner@example.com",
                   files: [ access.deep_merge("access" => { "name" => "cache" }) ])
    make(state: "applied", pr: 286, files: [ access.deep_merge("access" => { "name" => "cache" }) ], **merged)
    newest = ChangeRequest.maximum(:id)
    listed([ [ 264, c13.branch ], [ 267, c15.branch ], [ 270, live.branch ], [ 271, replan.branch ], [ 272, rejected.branch ], [ 279, elsewhere.branch ],
             [ 281, own_merged.branch ], [ 290, gone.branch ], [ 291, "access-ux-mockups" ], [ 292, c13.branch, "someone/op-works" ],
             [ 293, "console/change-#{newest + 1}" ] ])
    closing = { 264 => c13.branch, 267 => c15.branch, 272 => rejected.branch, 279 => elsewhere.branch, 290 => gone.branch }
    closing.each { |number, ref| open_pull(number, ref) }
    stub_request(:post, %r{#{api}/issues/\d+/comments}).to_return(status: 201, body: "{}")
    patches = closing.keys.to_h { [ _1, stub_request(:patch, "#{api}/pulls/#{_1}").with(body: { state: "closed" }.to_json).to_return(status: 200, body: "{}") ] }

    run = reconcile
    expect(run).to have_attributes(state: "succeeded", summary: "9 open pull requests of console changes; closed #264, #267, #272, #279, and #290.")
    expect(patches.values).to all(have_been_requested.once)
    expect(c13.reload).to have_attributes(state: "superseded", superseded_by: c14, failure: end_with("outside the access files. Superseded by change ##{c14.id}."))
    expect(c15.reload).to have_attributes(state: "superseded", superseded_by: c16, pull_live?: false)
    note = ->(change, later) { "Closed by the Homelab Cloud console: change ##{change.id} was superseded by ##{later.pr_number} (change ##{later.id}). Nothing of it was merged; its branch is left as it is." }
    expect(comment(264).with(body: { body: note.(c13, c14) }.to_json)).to have_been_made
    expect(comment(267).with(body: { body: note.(c15, c16) }.to_json)).to have_been_made
    expect(comment(272).with(body: { body: rejected.pull_close_note }.to_json)).to have_been_made
    expect(comment(279).with(body: { body: "Closed by the Homelab Cloud console: change ##{elsewhere.id} was merged through #280. Its branch is left as it is." }.to_json)).to have_been_made
    expect(comment(290).with(body: { body: "Closed by the Homelab Cloud console: it has no change ##{gone.id}. Its branch is left as it is." }.to_json)).to have_been_made
    [ 264, 267 ].each { expect(comment(_1)).to have_been_made.once } # the sweep's own close, no pull_close run besides
    expect(Run.where(job_type: "pull_close")).to be_empty
    expect(unknown.reload).to have_attributes(state: "failed", plan_again?: true)
    expect(lines(run)).to include("Pull request #293: change ##{newest + 1} is newer than any this console has, so it stays open.")
    [ 270, 271, 281, 285, 291, 292, 293 ].each { expect(a_request(:any, %r{#{api}/(pulls|issues)/#{_1}})).not_to have_been_made }
    expect(a_request(:delete, /.*/)).not_to have_been_made # no branch deleted
    expect(lines(run)).to include("Change ##{c13.id} is superseded by change ##{c14.id}, a later change of #{access_file}.",
                                  "Pull request #270: change ##{live.id} can still go on, so it stays open.", "Pull request #264 (change ##{c13.id}): closed.")
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_SUPERSEDED).count).to eq(2)
    expect(lines(run).join).not_to include(token)
  end

  it "reads every page of open pull requests, and leaves one closed meanwhile as it is" do
    first = make(state: "rejected", pr: 300)
    listed(Array.new(100) { [ 1000 + _1, "feature-#{_1}" ] })
    listed([ [ 300, first.branch ] ], page: 2)
    stub_request(:get, "#{api}/pulls/300").to_return(status: 200, body: { merged: false, state: "closed", head: { ref: first.branch, repo: { full_name: "hostilecity/op-works" } }, base: { ref: "main" } }.to_json)
    run = reconcile
    expect(run).to have_attributes(state: "succeeded", summary: "1 open pull request of console changes; closed none.")
    expect(lines(run)).to include("Pull request #300 (change ##{first.id}): already closed.")
  end

  it "goes on past a pull request GitHub fails on, then fails naming it; and stops at ten full pages" do
    one = make(state: "rejected", pr: 301)
    two = make(state: "rejected", pr: 302, files: [ access.deep_merge("access" => { "name" => "web" }) ])
    merged_now = make(state: "rejected", pr: 303, files: [ access.deep_merge("access" => { "name" => "db" }) ])
    listed([ [ 301, one.branch ], [ 302, two.branch ], [ 303, merged_now.branch ] ])
    stub_request(:get, "#{api}/pulls/301").to_return(status: 502)
    open_pull(302, two.branch)
    stub_request(:get, "#{api}/pulls/303").to_return(status: 200, body: { merged: true, state: "closed", head: { ref: merged_now.branch, repo: { full_name: "hostilecity/op-works" } }, base: { ref: "main" } }.to_json)
    stub_request(:post, "#{api}/issues/302/comments").to_return(status: 201, body: "{}")
    stub_request(:patch, "#{api}/pulls/302").to_return(status: 200, body: "{}")
    run = reconcile
    expect(run).to have_attributes(state: "failed", failure_reason: "error", summary: "3 open pull requests of console changes; closed #302.")
    expect(lines(run)).to include("Pull request #301 (change ##{one.id}): GitHub wouldn't read pull request #301 (HTTP 502)",
                                  "Pull request #303 (change ##{merged_now.id}): it was merged on GitHub just now: settle it by hand",
                                  "Failed: couldn't settle #301 and #303: see above")

    (1..10).each { |page| listed(Array.new(100) { [ (page * 1000) + _1, "feature-#{_1}" ] }, page:) }
    expect(lines(reconcile).last).to eq("Failed: GitHub lists more than 1000 open pull requests: the sweep reads at most 10 pages")
  end

  it "fails, saying why, when GitHub won't list them or isn't set up, and starts one sweep at a time, hourly" do
    stub_request(:get, "#{api}/pulls?state=open&base=main&per_page=100&page=1").to_return(status: 502)
    expect(reconcile).to have_attributes(state: "failed", failure_reason: "error")
    expect(lines(Run.last).last).to eq("Failed: GitHub wouldn't list the open pull requests (HTTP 502)")

    queued = Runs.reconcile_pulls!(actor: Audit::SYSTEM)
    expect(Runs.reconcile_pulls!(actor: Audit::SYSTEM)).to be_nil
    expect { PullReconcileScheduleJob.perform_now }.not_to change(Run, :count)
    queued.update_columns(state: "cancelled")
    expect { PullReconcileScheduleJob.perform_now }.to change(Run, :count).by(1)
    Run.update_all(state: "cancelled")
    Integration.for("github").update!(credential_box: nil, credential_set_at: nil)
    expect { PullReconcileScheduleJob.perform_now }.not_to change(Run, :count)
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml")).dig("production", "reconcile_pulls")
    expect(schedule).to eq("class" => "PullReconcileScheduleJob", "schedule" => "every hour at minute 27")
  end

  def lines(run) = run.log_lines.pluck(:text)
end

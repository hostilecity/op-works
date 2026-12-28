require "rails_helper"

# A change's plan and approval (P2-APPROVE-APPLY, FR-S.2, AC-2.4; mockup run.html).
RSpec.describe "Changes", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:totp_secret) { enrol_second_factor(operator).first }

  before { infrastructure_app!("hostilecity/op-works", actor: operator) }
  let(:plan_run) { Run.create!(job_type: "propose", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", summary: "2 to add, 0 to change, 0 to destroy.", **Run.starter_columns(operator)) }
  let(:change) do
    ChangeRequest.create!(root: "legacy/fleet", title: "Add stg-fleet", state: "waiting_for_approval", plan_run:, plan_hash: "f" * 64, head_sha: "b" * 40, base_sha: "a" * 40,
                          pr_number: 7, branch: "console/change-1",
                          files: [ { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" } } ],
                          **ChangeRequest.requested_by(operator))
  end

  def page = Nokogiri::HTML(response.body)

  def approve(code: totp_code(totp_secret), plan_hash: change.plan_hash) = post approve_change_request_path(change), params: { second_factor_code: code, plan_hash: }

  # VOLUME-DISKS part 3: a Grow's worker powered the instance off and didn't power it on again.
  it "says when the worker left a Grow's instance powered off, and takes the operator's word that its power is as wanted" do
    grow = ChangeRequest.new(root: "legacy/fleet", title: "Grow volume data on db-1", kind: "volume_grow", state: "failed", volume_path: "volumes/db-1/data.vmdk",
                             target_path: "tf-config/projects/fleet/instance_db-1.tf", merge_sha: "c" * 40, merged_at: Time.current,
                             volume_powered_off_at: Time.utc(2026, 12, 18, 9, 30), **ChangeRequest.requested_by(operator),
                             files: [ { "write" => { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 60, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net",
                                                     "disk_label" => "disk0", "disk_uuid" => true, "volumes" => [ { "name" => "data", "size_gb" => 200, "unit" => 1, "path" => "volumes/db-1/data.vmdk" } ] } } ])
    grow.save!(validate: false)
    get change_request_path(grow)
    expect(page.at_css("h1").text).to eq("db-1 may be off")
    expect(page.at_css("#change_notice .now").text).to eq("db-1 was shut down at 18 Dec 09:30 UTC for this change, and isn't known to be on again.")
    expect(page.css("#change_notice button").map(&:text)).to eq([ "db-1's power is how I want it" ]) # Try again would be refused until then
    post power_checked_change_request_path(grow)
    expect(flash[:notice]).to eq("Noted: the console no longer powers db-1 on for this change.")
    expect(grow.reload.volume_powered_off_at).to be_nil
    get change_request_path(grow)
    expect(page.css("#change_notice button").map(&:text)).to eq([ "Try again" ])
    post power_checked_change_request_path(grow)
    expect(flash[:notice]).to eq("There was nothing to confirm.")
  end

  # Review of #337: Settings, Fleet agent's changes stay for their history, read-only (owner, 2026-12-17).
  it "shows a fleet agent version change from before 2026-12-17 read-only, with its version, and takes no action on it" do
    old = ChangeRequest.new(root: "legacy/fleet", title: "Fleet agent 0.2.0 for new instances", kind: "agent_version", state: "failed", files: [ { "agent_version" => "0.2.0" } ],
                            target_path: "tf-config/generated/fleet_agent.tfvars", merge_sha: "c" * 40, merged_at: Time.current, pr_number: 9, **ChangeRequest.requested_by(operator))
    old.save!(validate: false) # as the rows from before are: the kind can't be made any more
    expect(old).to have_attributes(legacy?: true, legacy_agent_version: "0.2.0", plan_again?: false, paths: [ "tf-config/generated/fleet_agent.tfvars" ], file_operations: [])
    expect(ChangeRequest.plan_again).not_to include(old)
    old.update!(failure: "kept") # still saves: a legacy row is never checked against today's kinds' files
    get change_request_path(old)
    expect(response).to have_http_status(:ok)
    expect(page.at_css("h1").text).to eq("Fleet agent 0.2.0 for new instances")
    expect(page.at_css("#change_status").text).to eq("History")
    expect(page.at_css("#legacy_change").text.squish).to eq("An old kind of change, kept to read.")
    expect(page.text).to include("tf-config/generated/fleet_agent.tfvars", "#9 on GitHub")
    expect(page.css("form[action='#{plan_again_change_request_path(old)}']")).to be_empty
    [ plan_again_change_request_path(old), reject_change_request_path(old), approve_change_request_path(old) ].each do |path|
      post path, params: { second_factor_code: totp_code(totp_secret) }
      expect(response).to redirect_to(change_request_path(old))
      expect(flash[:alert]).to eq("Nothing was done: change ##{old.id} is a fleet agent version change kept for history. The release is now chosen when the agent is installed.")
    end
    expect(old.reload).to have_attributes(state: "failed", apply_run: nil)
    old.update_columns(files: [ "not a hash" ])
    expect(old.legacy_agent_version).to be_nil
    expect(ChangeRequest.new(kind: "retire").legacy_agent_version).to be_nil
  end

  it "shows the plan, the generated file, the pull request and the approval form, with no code box" do
    plan_run.update!(parameters: { "tenant" => "legacy/fleet", "change_request" => change.id }) # as propose! starts it
    get change_request_path(change)
    expect(response).to have_http_status(:ok)
    expect(page.text).to include("Needs you", "2 to add, 0 to change, 0 to destroy.", "tf-config/projects/fleet/instance_stg-fleet.tf", "generated",
                                 "#7 on GitHub", "bbbbbbb, the pull request's head", "aaaaaaa on main", "Requested by #{operator.email}")
    expect(page.at_css("a[href='https://github.com/hostilecity/op-works/pull/7']")).to be_present
    expect(page.at_css("input[name=plan_hash]")["value"]).to eq("f" * 64)
    expect(page.css("main input").map { _1["name"] }.compact - %w[authenticity_token]).to eq([ "plan_hash" ]) # no code box (owner, 2026-12-22)
    expect(page.css("a[href='#{run_path(plan_run)}']").map(&:text)).to eq([ "Full log", "Propose ##{plan_run.id}" ])
  end

  # Review of #243: rows recorded before VM-DNS-ZONE have no dns_zone in their values. They still render and save; only
  # writing such a file is refused (Generated::Writer).
  it "still shows, saves and reads a change recorded before VM-DNS-ZONE, without a zone" do
    old = ChangeRequest.create!(root: "legacy/fleet", title: "Request old-fleet in fleet (Legacy)", state: "applied", merge_sha: "c" * 40, merged_at: 1.day.ago,
                                files: [ { "write" => { "name" => "old-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest",
                                                        "fleet_agent" => true, "image_ovf" => "/rails/storage/images/d.ova" } } ],
                                **ChangeRequest.requested_by(operator))
    get change_request_path(old)
    expect(response).to have_http_status(:ok)
    expect(page.text).to include("tf-config/projects/fleet/instance_old-fleet.tf")
    expect(old.file_operations.sole.last.body).to include("zone_id     = var.cloudflare_zone_id")
    expect { old.update!(title: "Request old-fleet again in fleet (Legacy)") }.not_to raise_error
    expect(old.reload.title).to eq("Request old-fleet again in fleet (Legacy)")
  end

  # Owner, 2026-12-22: no approval needs a new code within the 8 hours. What a change does isn't looked at: the purpose
  # alone decides, so a retire, a rebuild without a backup and a volume's deletion go through here as this one does.
  it "approves on an earlier code" do
    SecondFactors.step_up(operator_session: OperatorSession.sole, code: totp_code(totp_secret), purpose: "approve")
    travel 1.hour
    approve(code: nil)
    expect(change.reload.state).to eq("applying")
  end

  it "asks for a code on a page of its own without a script, carrying the plan the page showed and the power-off tick" do
    change.update_columns(needs_power_off: true)
    get change_request_path(change)
    expect_second_factor_form(page.at_css("#approve_change"), "approve Create stg-fleet", fill: { "power_off" => "1" })
    expect(change.reload.state).to eq("waiting_for_approval")
  end

  it "refuses another plan before it spends a code, and again under its lock when the plan changes in between" do
    approve(code: nil, plan_hash: "e" * 64)
    expect(flash[:alert]).to eq("Something changed since you opened this page. Check it and approve again.")
    post approve_change_request_path(change), params: { plan_hash: { "a" => "b" } }
    expect(flash[:alert]).to start_with("Something changed")
    allow(SecondFactors).to receive(:step_up).and_wrap_original do |original, **given|
      change.update_columns(plan_hash: "d" * 64)
      original.call(**given)
    end
    approve(plan_hash: "f" * 64)
    expect(flash[:alert]).to eq("Something changed since you opened this page. Check it and approve again.")
    expect(change.reload).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil)
  end

  it "approves with a second factor only, binding the approval to the plan shown, and starts the apply (AC-2.4)" do
    approve(code: "000000")
    expect(response).to have_http_status(:forbidden)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil)
    expect(Run.where(job_type: "apply")).to be_empty

    approve(plan_hash: "e" * 64) # a plan replaced since the page loaded
    expect(flash[:alert]).to eq("Something changed since you opened this page. Check it and approve again.")
    expect(change.reload.state).to eq("waiting_for_approval")

    approve(code: totp_code(totp_secret, offset: 1))
    expect(change.reload).to have_attributes(state: "applying", approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40, approved_base_sha: "a" * 40,
                                             approved_by_label: operator.email)
    apply = change.apply_run
    expect(apply).to have_attributes(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => change.id })
    expect(AuditEvent.find_by!(action: "change_request.approved").changeset).to eq("plan_hash" => "f" * 64, "commit" => "b" * 40, "pull_request" => 7)
    get change_request_path(change)
    expect(page.text).to include("In progress", "Not started: Final checks", "Approved by #{operator.email}")
    expect(page.at_css("#approve_change")).to be_nil
    expect(page.css("a[href='#{run_path(apply)}']").map(&:text)).to eq([ "Apply ##{apply.id}" ])
  end

  it "links the newest run first: a second apply, not the first plan (the change page kept pointing at the plan)" do
    first_apply = Run.create!(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => change.id }, root: "legacy/fleet", state: "failed",
                              failure_reason: "exit_status", summary: "Apply failed.", **Run.starter_columns(operator))
    change.update!(state: "applying", apply_run: first_apply, approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40, approved_base_sha: "a" * 40,
                   approved_by_label: operator.email, approved_at: Time.current)
    get change_request_path(change)
    expect(page.at_css("a[href='#{run_path(first_apply)}']").text).to eq("View log")

    second_apply = Run.create!(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => change.id }, root: "legacy/fleet", state: "running",
                               **Run.starter_columns(operator))
    change.update!(apply_run: second_apply)
    get change_request_path(change)
    expect(page.at_css("a[href='#{run_path(second_apply)}']").text).to eq("View log")
    expect(page.css("a[href='#{run_path(plan_run)}']").map(&:text)).to eq([ "Full log" ])
    expect(change.latest_run).to eq(second_apply)

    replan = Run.create!(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => change.id }, root: "legacy/fleet", state: "running",
                         **Run.starter_columns(operator)) # Plan again: attached to the change only when it finishes
    get change_request_path(change)
    expect(page.at_css("a[href='#{run_path(replan)}']").text).to eq("View log")
    Run.create!(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => change.id + 1 }, root: "legacy/fleet", state: "running",
                **Run.starter_columns(operator)) # another change's
    expect(change.latest_run).to eq(replan)
  end

  it "says something changed since the approval when the apply's own plan waits for approval again (main moved)" do
    apply = Run.create!(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => change.id }, root: "legacy/fleet", state: "waiting_for_approval",
                        summary: "1 to change.", **Run.starter_columns(operator))
    change.update!(apply_run: apply, plan_run: apply)
    get change_request_path(change)
    expect(page.at_css("#change_notice .now").text).to eq("Something changed since you approved, so nothing was done. Check it and approve again.")
    expect(page.at_css("#no_summary").text).to eq("1 to change.")
    expect(page.css("a[href='#{run_path(apply)}']").map(&:text)).to eq([ "View log", "Full log", "Apply ##{apply.id}" ])
  end

  it "asks for a code even inside the step-up window: an approval is always fresh" do
    get change_request_path(change)
    post approve_change_request_path(change), params: { plan_hash: change.plan_hash }
    expect(response).to have_http_status(:forbidden)
    expect(change.reload.state).to eq("waiting_for_approval")
  end

  it "rejects without merging anything, and only while waiting" do
    post reject_change_request_path(change)
    expect(change.reload).to have_attributes(state: "rejected", ended_by_label: operator.email)
    expect(flash[:notice]).to include("Rejected")
    post reject_change_request_path(change)
    expect(flash[:notice]).to start_with("Only a change waiting for approval, or whose apply is waiting before the merge, can be rejected.")
    approve
    expect(change.reload.state).to eq("rejected")
    get change_request_path(change)
    expect(page.text).to include("Rejected by #{operator.email}.")
  end

  it "plans a merged change again after its apply failed, and only then" do
    post plan_again_change_request_path(change)
    expect(flash[:notice]).to eq("Only a failed change that offers Plan again can be planned again, once no later change of its file is open.")
    change.update!(state: "failed", merge_sha: "c" * 40, failure: "terraform apply exited with status 1", touched_at: Time.current)
    get change_request_path(change)
    expect(page.at_css("h1").text).to eq("Create stg-fleet didn't finish")
    expect(page.at_css("#change_notice").text.squish).to include("It failed partway, so stg-fleet may be partly changed.", "terraform apply exited with status 1", "Try again")
    expect(page.css("form[action='#{reject_change_request_path(change)}']")).to be_empty
    post plan_again_change_request_path(change)
    expect(change.reload.state).to eq("proposing")
    expect(Run.last).to have_attributes(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => change.id })
  end

  it "links a run to its change, and says what a proposing change is doing" do
    change.update!(state: "proposing", plan_run: nil)
    get change_request_path(change)
    expect(page.text).to include("Checking", "Not planned yet.", "You can approve once this is checked.")
    run = Runs.start!(job_type: "propose", parameters: { root: "legacy/fleet", change_request: change.id }, actor: operator)
    get run_path(run)
    expect(page.css("a[href='#{change_request_path(change)}']").map(&:text)).to eq([ "Change ##{change.id}", "Create stg-fleet", "Change ##{change.id}" ])
    expect(page.at_css("#run_change").text.squish).to eq("Part of Create stg-fleet Checking")
  end

  it "doesn't refresh itself while waiting for approval, so no newer plan slips under a code being typed (review R88-4)" do
    get change_request_path(change)
    expect(page.css("turbo-cable-stream-source")).to be_empty
    change.update!(state: "applying", approved_plan_hash: change.plan_hash)
    get change_request_path(change)
    expect(page.css("turbo-cable-stream-source").size).to eq(2)
  end

  it "says what a failure leaves: an open pull request and a new request, or Plan again when the merge may have happened (review R88-9)" do
    change.update!(state: "failed", failure: "GitHub wouldn't open the pull request (HTTP 422)")
    get change_request_path(change)
    expect(page.at_css("h1").text).to eq("Create stg-fleet can't go ahead")
    expect(page.at_css("title").text.strip).to eq("Create stg-fleet can't go ahead · Homelab Cloud")
    expect(page.at_css("#change_status").text).to eq("Needs attention")
    expect(page.at_css(".chg-meta").text).to start_with("Requested by") # not the title again
    expect(page.at_css(".chg-crumb").text.squish).to eq("Activity/Change ##{change.id}")
    expect(page.at_css("#change_notice").text.squish).to eq("Nothing was done. GitHub wouldn't open the pull request (HTTP 422) Make it again Dismiss")
    expect(page.css("form[action='#{plan_again_change_request_path(change)}']")).to be_empty
    change.update!(approved_at: Time.current)
    get change_request_path(change)
    expect(page.at_css("h1").text).to eq("Create stg-fleet stopped")
    expect(page.text).to include("Nothing was touched. Try again finds out where it stopped.")
    post plan_again_change_request_path(change)
    expect(change.reload.state).to eq("proposing")
  end

  # CHANGE-PR-CLEANUP: a plan refused for main's network project offers Plan again on the same change (#264), with Reject
  # beside it; a later change of the file supersedes a failed one, says so, and a worker run closes its pull request.
  it "offers Plan again and Reject on a refused plan, and says which change superseded a failed one" do
    change.update!(state: "failed", replan_head_sha: "b" * 40, failure: "the plan also changes module.tenant, outside the access files")
    get change_request_path(change)
    expect(page.at_css("h1").text).to eq("Couldn't check this change")
    expect(page.at_css("#change_notice .why").text).to eq("the plan also changes module.tenant, outside the access files")
    expect(page.css("form[action='#{reject_change_request_path(change)}']")).to be_present
    get root_path
    expect(page.at_css("section[aria-labelledby=bell_apply]").text.squish).to include("Needs attention (1)", "the plan also changes module.tenant", "Try again")
    dns_name = Generated::InstanceFile.full_dns_name(change.files.first["write"])
    web = Instance.create!(tenant: "legacy/fleet", name: "web", address: "module.web", in_git: true, in_state: true, dns_name:)
    post plan_again_change_request_path(change) # its name is another's by now (HOSTNAME-FIELD)
    expect(flash[:alert]).to eq("Nothing was planned: #{dns_name} is web's DNS name. Reject this change, then ask for it with another name.")
    expect(change.reload).to be_failed
    web.destroy!
    post plan_again_change_request_path(change)
    expect(flash[:notice]).to eq("Planning pull request #7 again. The new plan will wait for your approval.")

    change.reload.update!(state: "failed", replan_head_sha: nil, approved_at: nil)
    later = ChangeRequest.propose!(root: "legacy/fleet", title: "Add stg-fleet again", files: change.files, actor: operator)
    expect(change.reload).to have_attributes(state: "superseded", superseded_by: later)
    expect(Run.where(job_type: "pull_close").last.parameters).to eq("change_request" => change.id)
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_SUPERSEDED).last.changeset).to include("superseded_by" => later.id)
    get change_request_path(change)
    expect(page.at_css("#change_status").text).to eq("Replaced")
    expect(page.at_css("#change_replaced p").text.squish).to eq("Nothing was done. Create stg-fleet, change ##{later.id}, took its place.")
    expect(page.at_css("#change_replaced a")["href"]).to eq(change_request_path(later))
    post reject_change_request_path(later.tap { _1.update_columns(state: "waiting_for_approval", pr_number: nil) })
    expect(flash[:notice]).to eq("Rejected.")
  end

  # Review of #273: a change approved, then stopped around the merge, may have merged; only Plan again (asking GitHub)
  # or the sweep (finding its pull request open) settles it, never a later change of its file.
  it "never supersedes an approved change whose merge is unknown, and Plan again waits for the later change of its file" do
    change.update!(state: "failed", approved_at: Time.current, approved_head_sha: "b" * 40, approved_plan_hash: "f" * 64, failure: "the worker hit an error (Timeout)")
    later = ChangeRequest.propose!(root: "legacy/fleet", title: "Add stg-fleet again", files: change.files, actor: operator)
    expect(change.reload).to have_attributes(state: "failed", superseded_by: nil, plan_again?: true)
    expect(Run.where(job_type: "pull_close")).to be_empty
    expect(change.plan_again!(actor: operator)).to be(false) # the later change is pending: one change of a file at a time
    later.update_columns(state: "rejected")
    expect(change.plan_again!(actor: operator)).to be(true)
  end

  it "supersedes a refused plan's change before a Plan again that comes after it, which then finds nothing to do" do
    change.update!(state: "failed", replan_head_sha: "b" * 40)
    stale = ChangeRequest.find(change.id) # as a Plan again request loaded it, before the new request
    ChangeRequest.propose!(root: "legacy/fleet", title: "Add stg-fleet again", files: change.files, actor: operator)
    expect(stale.plan_again!(actor: operator)).to be(false) # its row lock reads superseded
    expect(change.reload).to have_attributes(state: "superseded", replan_head_sha: nil)
  end

  # FLEET-AGENT-SERVICE: a request no longer pre-registers or holds a token; one from before shows where its host stood.
  it "shows a request's pre-registration from before FLEET-AGENT-SERVICE as history, with nothing to do" do
    change.update_columns(state: "applied", fleet_state: "registered", fleet_host_id: 412)
    get change_request_path(change)
    expect(page.text).to include("Pre-registered in fleet-cmdb as host #412.")
    expect(page.text).not_to include("token", "Pre-register again")
    change.update_columns(fleet_state: "register_failed", fleet_note: "fleet-cmdb couldn't be reached")
    get change_request_path(change)
    expect(page.text).to include("Couldn't pre-register in fleet-cmdb.", "fleet-cmdb couldn't be reached")
    expect(page.css("form[action*='retire_fleet_host']")).to be_empty
  end

  describe "a retired VM's fleet-cmdb host (ADR 0015)" do
    let(:retire) do
      ChangeRequest.create!(root: "legacy/fleet", title: "Retire sandbox in fleet (Legacy)", kind: "retire", state: "applied", files: [ { "delete" => "tf-config/projects/fleet/instance_sandbox.tf" } ],
                            **ChangeRequest.requested_by(operator))
    end

    before { fleet_cmdb_dashboard! }

    it "shows each outcome, links the host, and retires it again only after a failure, and only while the name is free (review R107-B1)" do
      retire.update_columns(fleet_state: "retired", fleet_host_id: 245, fleet_note: "Retired sandbox in fleet-cmdb (#245); its agent credential is revoked.")
      get change_request_path(retire)
      expect(page.text).to include("Its host is retired in fleet-cmdb.", "its agent credential is revoked")
      expect(page.at_css("a[href='https://fleet.example.com/hosts/245']").text).to include("Open in fleet-cmdb")
      expect(page.css("form[action='#{retire_fleet_host_change_request_path(retire)}']")).to be_empty

      retire.update_columns(fleet_state: "by_hand", fleet_host_id: nil, fleet_note: "The console didn't pre-register sandbox's host, so it doesn't retire it.")
      get change_request_path(retire)
      expect(page.text).to include("Retire its host in fleet-cmdb yourself.", "sandbox is gone.")
      expect(page.at_css("#change_status").text).to eq("Done") # with a note: nothing here can be tried again
      expect(page.at_css("a[href='https://fleet.example.com/?q=sandbox']").text).to include("Find sandbox in fleet-cmdb")
      expect(page.css("form[action='#{retire_fleet_host_change_request_path(retire)}']")).to be_empty # never retried: no host is the console's
      post retire_fleet_host_change_request_path(retire)
      expect(flash[:notice]).to eq("Nothing was started: this page says where its fleet-cmdb host stands.")

      retire.update_columns(fleet_state: "absent", fleet_note: "fleet-cmdb has no host with the hostname sandbox.")
      get change_request_path(retire)
      expect(page.text).to include("fleet-cmdb has no matching host.", "Find sandbox in fleet-cmdb")
      expect(page.at_css("#change_status").text).to eq("Done")

      retire.update_columns(fleet_state: nil, fleet_host_id: 245)
      post retire_fleet_host_change_request_path(retire)
      expect(retire.reload).to have_attributes(fleet_state: "unchecked", fleet_note: include("fleet-cmdb isn't set up")) # still not set up
      get change_request_path(retire)
      expect(page.text).to include("Its host wasn't checked in fleet-cmdb.", "Try again")
      expect(page.at_css("#change_status").text).to eq("Needs attention")

      Instance.create!(tenant: "legacy/shadetree", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true)
      get change_request_path(retire)
      expect(page.text).to include("sandbox is in use again, so the console won't retire this host.")
      expect(page.css("form[action='#{retire_fleet_host_change_request_path(retire)}']")).to be_empty
      Instance.update_all(removed_at: Time.current)

      Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan", dashboard_url: "https://fleet.example.com" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }
      retire.update_columns(fleet_state: "retire_failed", fleet_note: "fleet-cmdb is busy: try again")
      get change_request_path(retire)
      expect(page.text).to include("sandbox is gone. Its host couldn't be retired in fleet-cmdb.", "Try again")
      post retire_fleet_host_change_request_path(retire)
      expect(flash[:notice]).to eq("Retiring the host in fleet-cmdb.")
      expect(retire.reload).to have_attributes(fleet_state: "retiring", fleet_run: Run.find_by!(job_type: "fleet_retire"))
      get change_request_path(retire)
      expect(page.text).to include("Retiring its host in fleet-cmdb.")
    end

    # FLEET-AGENT-SERVICE: the agent's Remove retires the host by the id the VM stores, and again only while it still does.
    it "retires the host of a Remove of the fleet agent again only while the VM still stores it" do
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
      Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan", dashboard_url: "https://fleet.example.com" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }
      removal = ChangeRequest.create!(root: "legacy/fleet", title: "Remove Fleet agent from web in fleet (Legacy)", kind: "services", state: "applied", fleet_host_id: 245,
                                      fleet_state: "retire_failed", fleet_note: "fleet-cmdb is busy: try again",
                                      files: [ { "services" => { "name" => "web", "services" => {}, "content" => "{}\n", "uninstall" => [ "fleet_agent" ] } } ],
                                      **ChangeRequest.requested_by(operator))
      get change_request_path(removal)
      expect(page.text).to include("The agent is gone from web. Its host couldn't be retired in fleet-cmdb.")
      expect(page.text).not_to include("Try again") # no VM stores the host
      web = Instance.create!(tenant: "legacy/fleet", name: "web", address: "module.web", in_git: true, in_state: true, fleet_host_id: 245)
      get change_request_path(removal)
      expect(page.text).to include("Try again")
      web.update!(fleet_host_id: 246) # installed again since, with a new host
      expect(removal.reload.fleet_retire_again?).to be(false)
      web.update!(fleet_host_id: 245)
      post retire_fleet_host_change_request_path(removal)
      expect(removal.reload).to have_attributes(fleet_state: "retiring", fleet_run: Run.find_by!(job_type: "fleet_retire"))
      other = ChangeRequest.create!(root: "legacy/fleet", title: "Services on web", kind: "services", state: "applied", fleet_state: "retire_failed",
                                    files: [ { "services" => { "name" => "web", "services" => {}, "content" => "{}\n" } } ], **ChangeRequest.requested_by(operator))
      expect([ other.removes_agent?, other.fleet_retire_again?, other.retire_fleet_host!(actor: operator) ]).to eq([ false, false, false ])

      # Failed after its uninstall: that part is done, and the page says so rather than "nothing was applied".
      removal.update_columns(state: "failed", merge_sha: "c" * 40, fleet_state: "retire_failed")
      get change_request_path(removal)
      expect(page.text).to include("The fleet agent is gone from web", "The rest didn't finish.")
      expect(page.css("button").map(&:text)).to include("Try again")
      expect(page.at_css("#retire_fleet_host")).to be_present
      removal.update_columns(merge_sha: nil)
      get change_request_path(removal)
      expect(page.text).to include("The fleet agent is gone from web", "The rest didn't finish.")
      expect(page.text).not_to include("Nothing was done")
    end
  end

  it "needs the VM-off confirmation to approve a plan that changes vCPU or memory (FR-2.3)" do
    change.update!(needs_power_off: true, kind: "resize")
    get change_request_path(change)
    expect(page.text).to include("The instance can be powered off for this")
    expect(page.at_css("input#power_off")["required"]).to be_present
    approve
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:alert]).to eq("Nothing was approved: confirm that the instance may be powered off for this change.")
    expect(change.reload.state).to eq("waiting_for_approval")
    expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(false) # the model checks it too
    # The same code still works: the missed box didn't spend it (review R91-6).
    post approve_change_request_path(change), params: { second_factor_code: totp_code(totp_secret), plan_hash: change.plan_hash, power_off: "1" }
    expect(change.reload.state).to eq("applying")
  end
end

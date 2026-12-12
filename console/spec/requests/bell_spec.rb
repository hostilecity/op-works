require "rails_helper"

# The top bar's bell (TOPBAR-BELL, FR-1.4, FR-S.6; mockups topbar-bell.html, topbar-bell-empty.html): what needs the
# owner, read on each page load from what the console already records, every project's, each item linking to where it's
# acted on. The top bar has no search box and no Help button.
RSpec.describe "The bell", :signed_in, type: :request do
  let(:now) { Time.utc(2026, 12, 12, 14, 20) }

  around { |example| travel_to(now) { example.run } }

  def page = Nokogiri::HTML(response.body)

  def bell = page.at_css("header details.bell")

  def groups = bell.css("section.bell-group").to_h { [ _1.at_css("h3").text, _1.css("a.bell-item").map { |a| a.text.squish } ] }

  def item(text) = bell.css("a.bell-item").find { _1.text.squish.include?(text) }

  def load = get(account_path)

  def change(name, state: "waiting_for_approval", project: "fleet", agent: false, **attributes)
    ChangeRequest.create!(project:, title: "Add #{name}", state:, pr_number: 7, branch: "console/change-#{name}",
                          files: [ { "write" => { "name" => name, "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest",
                                                  "image_ovf" => "/rails/storage/images/d.ova", "fleet_agent" => agent } } ],
                          **ChangeRequest.requested_by(operator), **attributes)
  end

  def run(job_type: "plan", state: "failed", parameters: { "project" => "fleet" }, **attributes)
    Run.create!(job_type:, state:, parameters:, project: parameters["project"], failure_reason: ("exit_status" if state == "failed"),
                finished_at: now - 1.hour, **Run.starter_columns(Audit::SYSTEM), **attributes)
  end

  def instance(name, project: "fleet", **attributes)
    Instance.create!(project:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", observed_at: now - 1.hour, **attributes)
  end

  def backed_up(name, status: nil, restore_test: nil, project: "fleet", **attributes)
    instance(name, project:, **attributes).tap do
      InstanceService.create!(project:, name:, state: "generated", services: { "backup_agent" => { "databases" => [ "app" ] } }, commit_sha: "a" * 40, synced_at: now)
      BackupCheck.create!(project:, name:, kind: "status", state: status, summary: "Status #{status}.", checked_at: now - 2.hours) if status
      BackupCheck.create!(project:, name:, kind: "restore_test", state: restore_test, summary: "Restore #{restore_test}.", checked_at: now - 3.hours) if restore_test
    end
  end

  it "has the logo link, the bell and the account menu, and no search box or Help button" do
    load
    header = page.at_css("header")
    expect(header.css("input[type=search]")).to be_empty
    expect(header.css("[aria-label=Help], [aria-label=Notifications]")).to be_empty
    expect(header.css("details").map { _1["data-controller"] }).to eq(%w[keep-open keep-open])
    expect(header.css("details").map { _1["data-action"] }.uniq).to eq([ "turbo:before-morph-attribute->keep-open#keep" ])
    expect(ApplicationHelper::ICONS).not_to have_key(:help)
  end

  it "says nothing needs you, and what it checked, with no badge" do
    load
    expect(bell["open"]).to be_nil
    expect(bell.at_css("summary")["aria-label"]).to eq("Needs you: nothing")
    expect(bell.at_css(".bell-badge")).to be_nil
    expect(bell.at_css(".bell-head").text.squish).to eq("Needs you Nothing")
    expect(bell.at_css(".bell-empty").text.squish).to eq("Nothing needs you No change waits for approval or needs planning again, no run has failed since its last success, " \
                                                         "backups are fine and every instance is healthy.")
    expect(bell.at_css(".bell-foot a")["href"]).to eq(activity_path)
    expect(bell.css("section")).to be_empty
  end

  it "isn't on the sign-in page" do
    delete sign_out_path
    get sign_in_path
    expect(page.at_css("details.bell")).to be_nil
  end

  it "lists changes waiting for approval, oldest first, then those whose token window closes within 4 hours, and an expired token as a failure" do
    plan = run(state: "succeeded", finished_at: Time.utc(2026, 12, 12, 13, 52))
    later = change("later", project: "shadetree")
    first = change("first", plan_run: plan)
    soon = change("soon", agent: true, token_box: "box".b, token_saved_at: now - 22.hours - 10.minutes) # approve by 15:10
    calm = change("calm", agent: true, token_box: "box".b, token_saved_at: now - 18.hours) # approve by 19:20: 5 hours away
    expired = change("expired", agent: true, token_box: nil)
    change("done", state: "applied")
    load
    expect(groups.keys).to eq([ "Approve before the deadline (2)", "Waiting for your approval (3)" ])
    expect(groups["Approve before the deadline (2)"]).to eq([
      "Failure: Change ##{expired.id}: Add expired fleet · Token expired: request a new one Review →",
      "Warning: Change ##{soon.id}: Add soon fleet · approve by 12 Dec 15:10 UTC, in about 1 hour, after which the token must be requested again Review →"
    ])
    expect(groups["Waiting for your approval (3)"]).to eq([
      "Change ##{later.id}: Add later shadetree · plan ready since 12 Dec 14:20 UTC Review →",
      "Change ##{first.id}: Add first fleet · plan ready since 12 Dec 13:52 UTC Review →",
      "Change ##{calm.id}: Add calm fleet · plan ready since 12 Dec 14:20 UTC Review →"
    ])
    expect(item("Add soon")["href"]).to eq(change_request_path(soon))
    expect(item("Add soon").at_css(".bell-due").text).to eq("approve by 12 Dec 15:10 UTC, in about 1 hour,")
    expect(bell.css("section").map { _1["aria-labelledby"] }).to eq(%w[bell_due bell_wait])
    expect(bell.css("section h3").map { _1["id"] }).to eq(%w[bell_due bell_wait])
    expect(bell.at_css("summary")["aria-label"]).to eq("Needs you: 5 items")
    expect(bell.at_css(".bell-badge").text).to eq("5")
    expect(bell.at_css(".bell-head").text.squish).to eq("Needs you 5 items All activity")
    expect(bell.at_css(".bell-panel")["role"]).to eq("region")
    expect(bell.at_css(".bell-panel")["aria-labelledby"]).to eq("bell_heading")

    soon.reject!(actor: operator)
    load
    expect(groups.keys).to eq([ "Approve before the deadline (1)", "Waiting for your approval (3)" ])
  end

  it "lists a pending change whose apply failed once, under Apply failed, and not its failed apply run, until it's planned again" do
    failed = change("broken", state: "failed", merge_sha: "c" * 40, merged_at: now - 2.hours, approved_at: now - 3.hours, failure: "Terraform exited 1")
    apply = run(job_type: "apply", parameters: { "project" => "fleet", "change_request" => failed.id }, finished_at: Time.utc(2026, 12, 12, 12, 5))
    failed.update!(apply_run: apply)
    ended = change("dropped", state: "failed", failure: "fleet-cmdb: refused") # never merged: ended, nothing to act on
    run(job_type: "fleet_preregister", parameters: { "project" => "fleet", "change_request" => ended.id })
    load
    expect(groups).to eq("Apply failed: plan again (1)" => [ "Failure: Change ##{failed.id}: Add broken fleet · apply failed 12 Dec 12:05 UTC: Terraform exited 1 Plan again →" ])
    expect(item("Add broken")["href"]).to eq(change_request_path(failed))

    failed.plan_again!(actor: operator)
    load
    expect(groups).to be_empty
  end

  it "lists failed runs not yet superseded, newest first, leaving out checks, integration checks, image builds and runs of a change" do
    run(created_at: now - 3.hours) # superseded by the later fleet plan, which failed too
    fleet = run(created_at: now - 2.hours, failure_reason: "locked")
    shadetree = run(parameters: { "project" => "shadetree" }, created_at: now - 90.minutes)
    run(parameters: { "project" => "platform" })
    run(parameters: { "project" => "platform" }, state: "queued", finished_at: nil) # a later run, whatever its outcome, supersedes it
    sync = run(job_type: "alias_sync", parameters: {}, failure_reason: "error")
    %w[service_check backup_check size_check restore_test].each { run(job_type: _1, parameters: { "project" => "fleet", "instance" => "web" }) }
    run(job_type: "integration_check", parameters: { "provider" => "github" })
    run(job_type: "image_build", parameters: { "image" => "debian13" })
    waiting = change("waiting")
    run(job_type: "propose", parameters: { "project" => "fleet", "change_request" => waiting.id })
    load
    expect(groups.keys).to eq([ "Waiting for your approval (1)", "Failed runs (3)" ])
    expect(groups["Failed runs (3)"]).to eq([
      "Failure: Alias sync ##{sync.id} the worker hit an error, 12 Dec 13:20 UTC; not run again since Log →",
      "Failure: Plan ##{shadetree.id} shadetree · a command exited with an error, 12 Dec 13:20 UTC; not run again since Log →",
      "Failure: Plan ##{fleet.id} fleet · another apply holds the Terraform root, 12 Dec 13:20 UTC; not run again since Log →"
    ])
    expect(item("Plan ##{fleet.id}")["href"]).to eq(run_path(fleet))

    run(state: "succeeded")
    load
    expect(groups["Failed runs (2)"].size).to eq(2)
  end

  it "lists backup problems and failed restore tests of current instances with a policy, and instances needing attention without their Backups chip" do
    waiting = backed_up("alpha", status: "waiting", restore_test: "ok")
    broken = backed_up("bravo", status: "failed", restore_test: "failed", project: "shadetree", power_state: "off")
    backed_up("charlie", status: "ok")
    backed_up("delta", status: "problem", removed_at: now - 1.day) # gone from main
    instance("echo").tap { BackupCheck.create!(project: "fleet", name: "echo", kind: "status", state: "failed", summary: "No policy.", checked_at: now) }
    drifted = instance("foxtrot", drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ])
    stopped = instance("golf", power_state: "off")
    instance("hotel")
    load
    expect(groups).to eq(
      "Backups (3)" => [
        "Warning: alpha: no backup yet fleet · Status waiting., 12 Dec 12:20 UTC Backups →",
        "Failure: bravo: backup check failed shadetree · Status failed., 12 Dec 12:20 UTC Backups →",
        "Failure: bravo: restore test failed shadetree · Restore failed., 12 Dec 11:20 UTC Backups →"
      ],
      "Instances needing attention (3)" => [
        "Failure: bravo · shadetree Failure: Stopped Open →",
        "Warning: foxtrot · fleet Warning: Configuration: 1 difference Open →",
        "Failure: golf · fleet Failure: Stopped Open →"
      ]
    )
    expect(item("alpha: no backup yet")["href"]).to eq(instance_path(waiting, tab: "backups"))
    expect(item("bravo · shadetree")["href"]).to eq(instance_path(broken))
    expect(item("foxtrot")["href"]).to eq(instance_path(drifted, tab: "overview"))
    expect(item("golf")["href"]).to eq(instance_path(stopped))
    expect(item("foxtrot").css(".attention-chip .sr-only").map(&:text)).to eq([ "Warning: " ])
    expect(item("golf").css("svg.bell-mark + .sr-only").map(&:text)).to eq([ "Failure: " ])
  end

  it "reads every source in the same few queries, however many instances and items" do
    backed_up("one", status: "problem", power_state: "off")
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/) }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { load }
      queries
    end
    few = count.call
    19.times { |i| backed_up("vm#{i}", status: "waiting", restore_test: "failed", power_state: "off", project: %w[fleet shadetree platform homealert][i % 4]) }
    expect(count.call).to eq(few)
    expect(bell.at_css(".bell-badge").text).to eq((2 + 19 * 3).to_s)
  end
end

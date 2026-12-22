require "rails_helper"

# The top bar's bell (TOPBAR-BELL, FR-1.4, FR-S.6; mockups topbar-bell.html, topbar-bell-empty.html): what needs the
# owner, read on each page load from what the console already records, every tenant's, each item linking to where it's
# acted on. The top bar has no search box and no Help button.
RSpec.describe "The bell", :signed_in, type: :request do
  let(:now) { Time.utc(2026, 12, 12, 14, 20) }

  around { |example| travel_to(now) { example.run } }

  def page = Nokogiri::HTML(response.body)

  def bell = page.at_css("header details.bell")

  def groups = bell.css("section.bell-group").to_h { [ _1.at_css("h3").text, _1.css("a.bell-item").map { |a| a.text.squish } ] }

  def item(text) = bell.css("a.bell-item").find { _1.text.squish.include?(text) }

  def load = get(account_path)

  def change(name, state: "waiting_for_approval", root: "legacy/fleet", agent: false, **attributes)
    ChangeRequest.create!(root:, title: "Add #{name}", state:, pr_number: 7, branch: "console/change-#{name}",
                          files: [ { "write" => { "name" => name, "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
                                                  "image_ovf" => "/rails/storage/images/d.ova", "fleet_agent" => agent } } ],
                          **ChangeRequest.requested_by(operator), **attributes)
  end

  def run(job_type: "plan", state: "failed", parameters: { "root" => "legacy/fleet" }, **attributes)
    Run.create!(job_type:, state:, parameters:, root: parameters["root"] || parameters["tenant"], failure_reason: ("exit_status" if state == "failed"),
                finished_at: now - 1.hour, **Run.starter_columns(Audit::SYSTEM), **attributes)
  end

  def instance(name, tenant: "legacy/fleet", **attributes)
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", observed_at: now - 1.hour, **attributes)
  end

  def backed_up(name, status: nil, restore_test: nil, tenant: "legacy/fleet", **attributes)
    instance(name, tenant:, **attributes).tap do
      InstanceService.create!(tenant:, name:, state: "generated", services: { "backup_agent" => { "databases" => [ "app" ] } }, commit_sha: "a" * 40, synced_at: now)
      BackupCheck.create!(tenant:, name:, kind: "status", state: status, summary: "Status #{status}.", checked_at: now - 2.hours) if status
      BackupCheck.create!(tenant:, name:, kind: "restore_test", state: restore_test, summary: "Restore #{restore_test}.", checked_at: now - 3.hours) if restore_test
    end
  end

  it "has the logo link, the bell and the account menu, and no search box or Help button" do
    load
    header = page.at_css("header")
    expect(header.css("input[type=search]")).to be_empty
    expect(header.css("[aria-label=Help], [aria-label=Notifications]")).to be_empty
    expect(header.css("details").map { _1["data-controller"] }).to eq(%w[top-menu top-menu])
    expect(header.css("details").map { _1["data-action"] }.uniq).to eq([ "toggle->top-menu#toggled turbo:before-morph-attribute->top-menu#keep" ])
    expect(ApplicationHelper::ICONS).not_to have_key(:help)
  end

  it "says nothing needs you, and what it checked, with no badge" do
    load
    expect(bell["open"]).to be_nil
    expect(bell.at_css("summary")["aria-label"]).to eq("Needs you: nothing")
    expect(bell.at_css(".bell-badge")).to be_nil
    expect(bell.at_css(".bell-head").text.squish).to eq("Needs you Nothing")
    expect(bell.at_css(".bell-empty").text.squish).to eq("Nothing needs you No change waits for approval or needs attention, no failed run is waiting to be run again, " \
                                                         "no backup has a problem and no instance needs attention.")
    expect(bell.at_css(".bell-foot a")["href"]).to eq(activity_path)
    expect(bell.css("section")).to be_empty
  end

  it "isn't on the sign-in page" do
    delete sign_out_path
    get sign_in_path
    expect(page.at_css("details.bell")).to be_nil
  end

  # No approval has a token deadline since FLEET-AGENT-SERVICE: every waiting change is listed in one group.
  it "lists changes waiting for approval, oldest plan first" do
    plan = run(state: "succeeded", finished_at: Time.utc(2026, 12, 12, 13, 52))
    later = change("later", root: "legacy/shadetree")
    first = change("first", plan_run: plan)
    calm = change("calm", agent: true)
    change("done", state: "applied")
    load
    expect(groups.keys).to eq([ "Waiting for your approval (3)" ])
    expect(groups["Waiting for your approval (3)"]).to eq([
      "Create first fleet (Legacy) Legacy · ready since 12 Dec 13:52 UTC Review →",
      "Create later shadetree (Legacy) Legacy · ready since 12 Dec 14:20 UTC Review →",
      "Create calm fleet (Legacy) Legacy · ready since 12 Dec 14:20 UTC Review →"
    ])
    expect(item("Create calm")["href"]).to eq(change_request_path(calm))
    expect(bell.css("section").map { _1["aria-labelledby"] }).to eq(%w[bell_wait])
    expect(bell.css("section h3").map { _1["id"] }).to eq(%w[bell_wait])
    expect(bell.at_css("summary")["aria-label"]).to eq("Needs you: 3 items")
    expect(bell.at_css(".bell-badge").text).to eq("3")
    expect(bell.at_css(".bell-head").text.squish).to eq("Needs you 3 items All activity")
    expect(bell.at_css(".bell-panel")["role"]).to eq("region")
    expect(bell.at_css(".bell-panel")["aria-labelledby"]).to eq("bell_heading")

    calm.reject!(actor: operator)
    load
    expect(groups.keys).to eq([ "Waiting for your approval (2)" ])
  end

  it "lists a pending change whose apply failed once, under Needs attention, and not its failed apply run, until it's planned again" do
    failed = change("broken", state: "failed", merge_sha: "c" * 40, merged_at: now - 2.hours, approved_at: now - 3.hours, failure: "Terraform exited 1")
    apply = run(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => failed.id }, finished_at: Time.utc(2026, 12, 12, 12, 5))
    failed.update!(apply_run: apply)
    ended = change("dropped", state: "failed", failure: "fleet-cmdb: refused") # never merged: ended, nothing to act on
    run(job_type: "fleet_preregister", parameters: { "tenant" => "legacy/fleet", "change_request" => ended.id })
    # Approved with a pull request, then stopped around the merge: not pending, but Try again asks GitHub and goes on.
    stopped = change("stopped", state: "failed", approved_at: now - 3.hours, failure: "The worker stopped while it was running", updated_at: Time.utc(2026, 12, 12, 13, 0))
    run(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => stopped.id }, failure_reason: "interrupted")
    load
    expect(groups).to eq("Needs attention (2)" => [
      "Failure: Create broken fleet (Legacy) Legacy · 12 Dec 12:05 UTC: Terraform exited 1 Try again →",
      "Failure: Create stopped fleet (Legacy) Legacy · 12 Dec 13:00 UTC: The worker stopped while it was running Try again →"
    ])
    expect(item("Create broken")["href"]).to eq(change_request_path(failed))
    expect(ChangeRequest.plan_again.to_a).to eq(ChangeRequest.where(state: "failed").select(&:plan_again?))

    failed.plan_again!(actor: operator)
    stopped.plan_again!(actor: operator)
    load
    expect(groups).to be_empty
  end

  it "lists a tenant waiting for its interface to be assigned by hand, linking to the tenant's page (PROJECT-PAGES)" do
    new_tenant!("homealert", posture: "private", vlan_id: 2901, subnet: "10.29.192.0/28", state: "awaiting_assignment")
    load
    expect(groups["Tenant waiting for you (1)"]).to eq([ "Warning: Tenant homealert: assign t_homealert by hand homealert · OPNsense refused the assignment Assign →" ])
    expect(item("Tenant homealert")["href"]).to eq(tenant_path("homealert", anchor: "assign"))
  end

  it "escapes what changes and runs say" do
    change("escaped", kind: "resize").tap { _1.update_columns(kind: "access_list", title: "<script>alert(1)</script>") } # a kind whose title is kept as it is
    change("failing", state: "failed", merge_sha: "c" * 40, failure: "<script>alert(2)</script><b>bold</b>")
    load
    expect(bell.css("script, .bell-text span b")).to be_empty
    expect(bell.text).to include("<script>alert(1)</script>", "<script>alert(2)</script><b>bold</b>")
    expect(response.body).not_to include("<script>alert(")
  end

  it "lists failed runs not yet superseded, newest first, leaving out checks, integration checks, image builds and runs of a change" do
    run(created_at: now - 3.hours) # superseded by the later fleet plan, which failed too
    fleet = run(created_at: now - 2.hours, failure_reason: "locked")
    shadetree = run(parameters: { "tenant" => "legacy/shadetree" }, created_at: now - 90.minutes)
    run(parameters: { "tenant" => "legacy/platform" })
    run(parameters: { "tenant" => "legacy/platform" }, state: "queued", finished_at: nil) # a later run, whatever its outcome, supersedes it
    sync = run(job_type: "alias_sync", parameters: {}, failure_reason: "error")
    %w[service_check backup_check size_check restore_test].each { run(job_type: _1, parameters: { "tenant" => "legacy/fleet", "instance" => "web" }) }
    run(job_type: "integration_check", parameters: { "provider" => "github" })
    run(job_type: "image_build", parameters: { "image" => "debian13" })
    waiting = change("waiting")
    run(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => waiting.id })
    load
    expect(groups.keys).to eq([ "Waiting for your approval (1)", "Other activity that failed (3)" ])
    expect(groups["Other activity that failed (3)"]).to eq([
      "Failure: Couldn't read the firewall's aliases the worker hit an error, 12 Dec 13:20 UTC; not run again since Log →",
      "Failure: Couldn't check for drift in shadetree (Legacy) shadetree (Legacy) Legacy · a command exited with an error, 12 Dec 13:20 UTC; not run again since Log →",
      "Failure: Couldn't check for drift in fleet (Legacy) fleet (Legacy) Legacy · another apply holds the Terraform root, 12 Dec 13:20 UTC; not run again since Log →"
    ])
    expect(item("drift in fleet")["href"]).to eq(run_path(fleet))
    expect(item("aliases")["href"]).to eq(run_path(sync))
    expect(item("drift in shadetree")["href"]).to eq(run_path(shadetree))

    run(state: "succeeded")
    load
    expect(groups["Other activity that failed (2)"].size).to eq(2)
  end

  # CHANGE-STEPS made such a run a step of its change: the bell says so once, under the change, and links to its page.
  describe "a failed run that follows a change" do
    let(:apply) { run(job_type: "apply", state: "succeeded", parameters: { "root" => "legacy/fleet" }) }
    let(:add) { change("db-1", state: "applied", apply_run: apply) }

    def volumes(**) = run(job_type: "volumes", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1" }, **)

    before { instance("db-1") }

    it "is the change's item, for its first run and for another try, and one item either way" do
      ChangeStep.create!(change_request: add, apply_run: apply, run: volumes(created_at: now - 2.hours), name: "check_volumes", state: "follows", created_at: now - 2.hours)
      load
      item = "Failure: Create db-1 fleet (Legacy) Legacy · Couldn't check db-1's volumes, 12 Dec 13:20 UTC Open →"
      expect(groups).to eq("Needs attention (1)" => [ item ])
      expect(bell.at_css("a.bell-item")["href"]).to eq(change_request_path(add))
      volumes # tried again, from the change's page or the run's, which names no change
      load
      expect(groups).to eq("Needs attention (1)" => [ item ])
      volumes(state: "succeeded")
      load
      expect(groups).to be_empty
    end

    it "goes once a later run of any kind did the work, as the change's page says" do
      ChangeStep.create!(change_request: add, apply_run: apply, run: volumes(created_at: now - 2.hours), name: "check_volumes", state: "follows", created_at: now - 2.hours)
      run(job_type: "volumes", state: "succeeded", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1", "change_request" => 0 })
      load
      expect(groups).to be_empty
    end

    it "stays other activity when it follows no change" do
      failed = volumes
      load
      expect(groups).to eq("Other activity that failed (1)" => [ "Failure: Couldn't set up volumes on db-1 fleet (Legacy) Legacy · a command exited with an error, 12 Dec 13:20 UTC; not run again since Log →" ])
      expect(bell.at_css("a.bell-item")["href"]).to eq(run_path(failed))
    end
  end

  it "takes a failed restore as superseded by any later restore of the instance, and drops runs of a gone instance or tenant" do
    instance("web")
    instance("old", removed_at: now - 1.day)
    restore = ->(name, database, **attributes) { run(job_type: "restore", parameters: { "tenant" => "legacy/fleet", "instance" => name, "database" => database }, **attributes) }
    superseded = restore.("web", "app", created_at: now - 2.hours)
    kept = restore.("web", "billing", created_at: now - 1.hour) # another database: a later restore of the instance
    restore.("old", "app") # gone from main
    run(parameters: { "root" => "legacy/retired" }) # no longer a tenant
    network = run(parameters: { "root" => "network" })
    load
    expect(bell.css("a.bell-item").pluck("href")).to eq([ run_path(network), run_path(kept) ])
    expect(item("restore a database on web").text.squish).to eq("Failure: Couldn't restore a database on web fleet (Legacy) Legacy · a command exited with an error, 12 Dec 13:20 UTC; not run again since Log →")
    expect(bell.css("a.bell-item").pluck("href")).not_to include(run_path(superseded))
  end

  it "lists backup problems and failed restore tests of current instances with a policy, and instances needing attention without a Services chip about backups" do
    waiting = backed_up("alpha", status: "waiting", restore_test: "ok")
    broken = backed_up("bravo", status: "failed", restore_test: "failed", tenant: "legacy/shadetree", power_state: "off")
    backed_up("charlie", status: "ok")
    backed_up("delta", status: "problem", removed_at: now - 1.day) # gone from main
    instance("echo").tap { BackupCheck.create!(tenant: "legacy/fleet", name: "echo", kind: "status", state: "failed", summary: "No policy.", checked_at: now) }
    drifted = instance("foxtrot", drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ])
    stopped = instance("golf", power_state: "off")
    instance("hotel")
    load
    expect(groups).to eq(
      "Backups (3)" => [
        "Warning: alpha: no backup yet fleet (Legacy) Legacy · Status waiting., 12 Dec 12:20 UTC Backups →",
        "Failure: bravo: backup check failed shadetree (Legacy) Legacy · Status failed., 12 Dec 12:20 UTC Backups →",
        "Failure: bravo: restore test failed shadetree (Legacy) Legacy · Restore failed., 12 Dec 11:20 UTC Backups →"
      ],
      "Instances needing attention (3)" => [
        "Failure: bravo · shadetree (Legacy) Legacy Failure: Stopped Open →",
        "Warning: foxtrot · fleet (Legacy) Legacy Warning: Configuration: 1 difference Open →",
        "Failure: golf · fleet (Legacy) Legacy Failure: Stopped Open →"
      ]
    )
    expect(item("alpha: no backup yet")["href"]).to eq(instance_path(waiting, tab: "postgres", anchor: "backups"))
    expect(item("bravo · shadetree")["href"]).to eq(instance_path(broken))
    expect(item("foxtrot")["href"]).to eq(instance_path(drifted, tab: "overview"))
    expect(item("golf")["href"]).to eq(instance_path(stopped))
    expect(item("foxtrot").css(".attention-chip .sr-only").map(&:text)).to eq([ "Warning: " ])
    expect(item("golf").css("svg.bell-mark + .sr-only").map(&:text)).to eq([ "Failure: " ])
  end

  it "keeps a Services chip's other reasons when it leaves out the backup failure the Backups group lists" do
    vm = backed_up("india", status: "failed")
    run = Run.create!(job_type: "service_check", parameters: {}, root: "legacy/fleet", state: "succeeded", **Run.starter_columns(Audit::SYSTEM))
    ServiceCheck.create!(tenant: "legacy/fleet", name: "india", run:, state: "drifted", changed_tasks: 3, checked_at: now - 1.hour)
    load
    expect(groups["Backups (1)"]).to eq([ "Failure: india: backup check failed fleet (Legacy) Legacy · Status failed., 12 Dec 12:20 UTC Backups →" ])
    expect(groups["Instances needing attention (1)"]).to eq([ "Warning: india · fleet (Legacy) Legacy Warning: Services: 3 tasks would change Open →" ])
    expect(item("india · fleet")["href"]).to eq(instance_path(vm, tab: "services"))
  end

  it "shows an installed fleet agent offline on the Services chip when the backup problem beside it is listed under Backups" do
    vm = backed_up("juliet", status: "problem", fleet_host_id: 7, fleet_liveness: "offline", fleet_read_at: now - 1.hour)
    InstanceService.for(vm).update!(services: { "backup_agent" => { "databases" => [ "app" ] }, "fleet_agent" => {} })
    load
    expect(groups["Backups (1)"]).to eq([ "Failure: juliet: backups need attention fleet (Legacy) Legacy · Status problem., 12 Dec 12:20 UTC Backups →" ])
    expect(groups["Instances needing attention (1)"]).to eq([ "Failure: juliet · fleet (Legacy) Legacy Failure: Services: Agent offline Open →" ])
    expect(item("juliet · fleet")["href"]).to eq(instance_path(vm, tab: "overview", anchor: "agent_heading"))
  end

  it "shows an instance's disk filling from only its first and latest samples, as Instances does from the whole window" do
    vm = instance("data")
    (0..10).each do |day|
      taken_at = now - 1.hour - (10 - day).days
      SizeSample.create!(tenant: "legacy/fleet", name: "data", kind: "filesystem", subject: "/", bytes: (30 + day) * 1.gigabyte, capacity: 45.gigabytes, taken_at:)
      SizeSample.create!(tenant: "legacy/fleet", name: "data", kind: "filesystem", subject: "/old", bytes: 1.gigabyte, capacity: 2.gigabytes, taken_at:) if day < 5 # unmounted since
      SizeSample.create!(tenant: "legacy/fleet", name: "data", kind: "database", subject: "app", bytes: 1.gigabyte, taken_at:)
    end
    load
    expect(groups).to eq("Instances needing attention (1)" => [ "Failure: data · fleet (Legacy) Legacy Failure: Disk: 89% used Open →" ])
    expect(item("data")["href"]).to eq(disks_path(instance: vm.name))
    get instances_path
    expect(page.css("tbody a.attention-chip").map { _1.text.squish }).to eq([ "Failure: Disk: 89% used" ])
  end

  it "reads every source in the same few queries, however many instances and items" do
    backed_up("one", status: "problem", power_state: "off")
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/) }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { load }
      queries
    end
    tables = Hash.new(0)
    counter = ->(*, payload) { payload[:sql].scan(/FROM "(\w+)"/).flatten.uniq.each { tables[_1] += 1 } unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }
    sizes = []
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      ActiveSupport::Notifications.subscribed(->(*, payload) { sizes << payload[:sql] if payload[:sql].include?('FROM "size_samples"') }, "sql.active_record") { load }
    end
    # Each instance signal's rows once, not again for the instance rows; sizes as each instance's latest and first only.
    expect(tables.slice("instances", "instance_services", "service_checks", "size_samples")).to eq("instances" => 1, "instance_services" => 1, "service_checks" => 1, "size_samples" => 2)
    expect(tables["backup_checks"]).to eq(2) # the latest status and the latest restore test
    expect(sizes).to all(include("DISTINCT ON"))
    few = count.call
    19.times { |i| backed_up("vm#{i}", status: "waiting", restore_test: "failed", power_state: "off", tenant: %w[legacy/fleet legacy/shadetree legacy/platform legacy/homealert][i % 4]) }
    expect(count.call).to eq(few)
    expect(bell.at_css(".bell-badge").text).to eq((2 + 19 * 3).to_s)
  end
end

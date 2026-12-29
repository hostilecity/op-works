require "rails_helper"

# Activity (ACTIVITY-CHANGES, FR-1.4; NEW-LOOK, mockup activity-v3.html): changes first, one status each,
# then the runs that belong to none, or every run. Filters are in the address, and an address from before still opens the
# runs it named.
RSpec.describe "Activity", :signed_in, type: :request do
  let(:now) { Time.utc(2026, 12, 21, 16, 40) }

  around { |example| travel_to(now) { example.run } }

  before do
    # What each kind's files must be is ChangeRequest's specs'.
    %i[files_match_kind files_are_generated_files].each { |check| allow_any_instance_of(ChangeRequest).to receive(check) }
  end

  def page = Nokogiri::HTML(response.body)

  def rows = page.css(".list > .tn")

  # [title, its place or what came of it, status, who, when].
  def said(row) = [ row.at_css(".who strong"), row.at_css(".who small"), row.at_css(".stt"), row.at_css(".by"), row.at_css(".tm") ].map { _1&.text&.squish }

  def links = rows.css("a.hit").pluck("href")

  # { a day's heading => how many rows it has }.
  def days = page.css("h2.sh").to_h { [ _1.text, _1.next_element.css(".tn").size ] }

  # The filter row's segments: [label and count, address, whether it is on].
  def segments = page.css(".segs a").map { [ _1.text, _1["href"], _1["aria-current"] ] }

  def none = page.at_css("#none")&.text&.squish

  def instance(tenant, name, **) = Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, **)

  def change!(kind, name, title: "A change", root: "legacy/fleet", state: "applied", path: "tf-config/projects/fleet/instance_#{name}.tf", files: [ { "write" => { "name" => name } } ], **rest)
    ChangeRequest.new(kind:, title:, files:, root:, state:, created_at: now - ChangeRequest.count.minutes, **rest, **ChangeRequest.requested_by(operator)).tap do |made|
      made.valid?
      made.target_path = path
      made.save!(validate: false)
    end
  end

  def run!(type = "plan", state: "succeeded", root: "legacy/fleet", parameters: { "root" => root }, actor: Audit::SYSTEM, **)
    Run.create!(job_type: type, state:, root:, parameters:, failure_reason: ("error" if state == "failed"), **Run.starter_columns(actor), **)
  end

  # An applied change and the run that follows its apply.
  def followed!(name, state, step: "check_volumes", type: "volumes", kind: "request", **)
    apply = run!("apply", parameters: {})
    change!(kind, name, apply_run: apply, **).tap do |change|
      apply.update!(parameters: { "change_request" => change.id })
      ChangeStep.create!(change_request: change, apply_run: apply, run: run!(type, state:, root: change.root, parameters: { "tenant" => change.root, "instance" => name }), name: step, state: "follows")
    end
  end

  # Those the query cache answers count too: whether two lists of ids are the same is chance.
  def queries
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  describe "Changes" do
    it "lists every change, newest first, with its tenant, its one status, who asked for it and when, each opening its page" do
      waiting = change!("resize", "web-1", state: "waiting_for_approval")
      stopped = followed!("db-1", "failed")
      going = followed!("db-2", "running")
      moved = change!("move", "app-1", source_root: "legacy/fleet", root: "legacy/shadetree", state: "superseded", superseded_by: waiting, created_at: now - 1.day - 3.minutes)
      old = change!("retire", "old-1", created_at: Time.utc(2025, 12, 16))
      get activity_path
      expect(response).to have_http_status(:ok)
      expect(links).to eq([ waiting, stopped, going, moved, old ].map { change_request_path(_1) })
      expect(rows.map { said(_1) }).to eq([
        [ "Resize web-1", "fleet (Legacy)", "Approve it", "operator", "16:40 UTC" ],
        [ "Create db-1", "fleet (Legacy)", "Didn't finish Couldn't check db-1's volumes", "operator", "16:39 UTC" ],
        [ "Create db-2", "fleet (Legacy)", "Under way Checking db-2's volumes", "operator", "16:38 UTC" ],
        [ "Move app-1 to shadetree (Legacy)", "fleet (Legacy) → shadetree (Legacy)", "Replaced", "operator", "16:37 UTC" ],
        [ "Retire old-1", "fleet (Legacy)", "Done", "operator", "00:00 UTC" ]
      ])
      expect(days).to eq("Today" => 3, "Yesterday" => 1, "Tuesday, 16 December 2025" => 1)
      expect(rows.last.at_css("time")["title"]).to eq("16 Dec 00:00 UTC")
      expect(rows.first.at_css(".by span")["title"]).to eq("operator@example.com")
      expect(rows.map { _1.at_css(".stt")["class"] }).to eq([ "stt wait", "stt bad", "stt run", "stt off", "stt ok" ])
      expect(rows.map { _1.at_css(".ico")["class"] }).to eq([ "ico blu", "ico red", "ico blu", "ico gry", "ico grn" ])
      expect(page.at_css("h1 + p").text).to eq("2 changes need you") # one to approve, one that didn't finish
      expect(page.css("nav[aria-label=Activity] a").map { [ _1.text, _1["href"], _1["aria-current"] ] })
        .to eq([ [ "Changes", "/activity", "page" ], [ "Checks and backups", "/activity/other", nil ], [ "Audit log", "/activity/audit", nil ] ])
      expect(page.css("turbo-cable-stream-source").size).to eq(2)
      expect(page.css("meta[name^='turbo-refresh']").to_h { [ _1["name"], _1["content"] ] }).to eq("turbo-refresh-method" => "morph", "turbo-refresh-scroll" => "preserve")
    end

    it "says when there are none, and links today's checks and backups with their failures" do
      get activity_path
      expect([ none, page.at_css("h1 + p").text ]).to eq([ "No changes yet", "Nothing needs you" ])
      expect(page.at_css("#other_activity_today").text).to eq("Checks and backups: 0 today")
      run!
      run!(state: "failed", root: "legacy/shadetree")
      run!(state: "failed", created_at: now - 1.day)
      get activity_path
      expect(page.at_css("#other_activity_today").text).to eq("Checks and backups: 2 today, 1 didn't finish")
      get activity_path(tenant: "legacy/fleet")
      expect(page.at_css("#other_activity_today").then { [ _1.text, _1["href"] ] }).to eq([ "Checks and backups: 1 today", "/activity/other?tenant=legacy%2Ffleet" ])
    end

    it "filters by type, every kind being of one, and a system disk's growth a disk's" do
      kinds = { "instances" => %w[request rename resize rebuild retire move rail_move tidy revert put_back], "disks" => %w[volume_add volume_attach volume_grow volume_detach volume_delete], "services" => %w[services agent_version],
                "access" => %w[access access_migrate access_control access_list ssh_key], "tenants" => %w[tenant tenant_root deploy_key] }
      expect(kinds.values.flatten).to match_array(ChangeRequest::KINDS + ChangeRequest::LEGACY_KINDS)
      expect(ChangeList::KINDS).to eq(kinds)
      resize = change!("resize", "web-1", title: "Resize web-1")
      disk = change!("resize", "db-1", title: "Grow db-1's system disk")
      add = change!("volume_add", "db-2")
      get activity_path(type: "instances")
      expect(links).to eq([ change_request_path(resize) ])
      get activity_path(type: "disks")
      expect(links).to eq([ disk, add ].map { change_request_path(_1) })
      expect(page.at_css("select#type option[selected]").text).to eq("Disks")
      docker = change!("services", "web-1", path: "tf-config/projects/fleet/instance_web-1.services.yml")
      get activity_path(type: "services")
      expect(links).to eq([ change_request_path(docker) ])
    end

    it "filters by status as each change's page says it, whatever settles it" do
      list = { "needs_you" => [ change!("resize", "a", state: "waiting_for_approval") ], "in_progress" => [ change!("resize", "b", state: "proposing"), followed!("c", "queued") ],
               "needs_attention" => [ change!("resize", "d", state: "failed", merge_sha: "c" * 40), followed!("e", "failed") ], "done" => [ change!("resize", "f"), followed!("g", "succeeded") ],
               "not_done" => [ change!("resize", "h", state: "rejected"), change!("resize", "i", state: "failed"), change!("agent_version", "j", files: []) ] }
      list.each do |status, changes|
        get activity_path(status:)
        expect(links).to eq(changes.map { change_request_path(_1) }), status
        changes.each { expect_lists_to_agree(_1) }
      end
      expect(page.css("select#status option").map(&:text)).to eq([ "Any status", "Needs you", "Under way", "Didn't finish", "Done", "Not done" ])
    end

    it "has the statuses that matter most as segments, counted under the other filters, which they keep" do
      instance("legacy/fleet", "web")
      change!("resize", "web", state: "waiting_for_approval")
      2.times { |i| change!("resize", "b#{i}", state: "proposing") }
      followed!("web", "failed")
      change!("volume_add", "db", state: "waiting_for_approval")
      get activity_path
      expect(segments).to eq([ [ "All", "/activity", "true" ], [ "Needs you2", "/activity?status=needs_you", nil ], [ "Under way2", "/activity?status=in_progress", nil ], [ "Didn't finish1", "/activity?status=needs_attention", nil ] ])
      get activity_path(type: "instances", instance: "legacy/fleet/web", status: "needs_you")
      expect(rows.size).to eq(1)
      kept = "instance=legacy%2Ffleet%2Fweb"
      expect(segments).to eq([ [ "All", "/activity?#{kept}&type=instances", nil ], [ "Needs you1", "/activity?#{kept}&status=needs_you&type=instances", "true" ],
                               [ "Under way0", "/activity?#{kept}&status=in_progress&type=instances", nil ], [ "Didn't finish1", "/activity?#{kept}&status=needs_attention&type=instances", nil ] ])
      expect(page.at_css("h1 + p").text).to eq("3 changes need you") # all of them
      expect(page.at_css("noscript input[type=submit]")["value"]).to eq("Filter")
    end

    it "lists and counts under a tenant only its own changes of a status" do
      ours, theirs = %w[legacy/fleet legacy/shadetree].map do |root|
        change!("resize", "web", root:, state: "waiting_for_approval", path: "tf-config/projects/#{root}/instance_web.tf")
        change!("resize", "db", root:, state: "failed", path: "tf-config/projects/#{root}/instance_db.tf")
        change!("resize", "job", root:, state: "applied")
      end.map(&:root)
      [ ours, theirs ].each do |tenant|
        ChangePage::GROUPS.each_key do |status|
          expect(ChangeList.new({ tenant:, status: }).scope.pluck(:root).uniq - [ tenant ]).to eq([]), status
        end
        get activity_path(tenant:, status: "needs_you")
        expect(rows.size).to eq(1)
        expect(segments.map { _1.first[/\d+/] }).to eq([ nil, "1", "0", ChangePage.for(ChangeRequest.where(root: tenant)).count { |each| each.group == "needs_attention" }.to_s ])
      end
    end

    it "has an icon for what each change is about" do
      icons = { "request" => :instances, "resize" => :up, "volume_add" => :disks, "services" => :services, "access" => :shield, "tenant_root" => :tenants }
      icons.each { |kind, icon| expect(ApplicationController.helpers.change_icon(ChangeRequest.new(kind:, title: "x"))).to eq(icon), kind }
      expect(ApplicationController.helpers.change_icon(ChangeRequest.new(kind: "resize", title: "Grow db-1's system disk"))).to eq(:disks)
    end

    # INSTANCE-RENAME: what came before it is under the old name, which another instance may have since.
    it "finds a renamed instance's changes under each name it had, and none of another's that took one after it" do
      instance("legacy/fleet", "shop")
      instance("legacy/fleet", "web")
      before = change!("resize", "web")
      renamed = change!("rename", "shop", renamed_from: "web", rename_step: "done")
      after = change!("resize", "shop")
      taken = change!("request", "web")
      under_way = change!("rename", "store", renamed_from: "shop", state: "applying", approved_plan_hash: "f" * 64)
      get activity_path(instance: "legacy/fleet/shop")
      expect(links).to match_array([ before, renamed, after, under_way ].map { change_request_path(_1) })
      get activity_path(instance: "legacy/fleet/web")
      expect(links).to include(change_request_path(taken))
      expect(links).not_to include(change_request_path(after))
    end

    it "filters by instance, its rules and its way between tenants included, and by tenant, whose instances alone it then offers" do
      instance("legacy/fleet", "web")
      instance("legacy/shadetree", "app")
      own = [ change!("resize", "web"), change!("services", "web", path: "tf-config/projects/fleet/instance_web.services.yml"), change!("access", "web", root: "network", path: "tf-config/projects/network/access_web.tf"),
              change!("move", "web", source_root: "legacy/shadetree") ]
      change!("resize", "web-2")
      other = change!("resize", "app", root: "legacy/shadetree", path: "tf-config/projects/shadetree/instance_app.tf")
      get activity_path(instance: "legacy/fleet/web")
      expect(links).to eq(own.map { change_request_path(_1) })
      expect(page.at_css("select#instance option[selected]").text).to eq("web (fleet (Legacy))")
      get activity_path(tenant: "legacy/shadetree")
      expect(links).to eq([ own.last, other ].map { change_request_path(_1) })
      expect(page.css("select#instance option").map(&:text)).to eq([ "Any instance", "app" ])
      expect(page.at_css("a.clear")["href"]).to eq("/activity")
    end

    it "ignores a value it doesn't know, refuses a tenant it doesn't, and keeps the address short" do
      change!("resize", "web-1")
      get activity_path(type: "rm -rf", status: "gone", instance: "legacy/fleet/nobody", state: "gone")
      expect(rows.size).to eq(1)
      expect(page.css("select option[selected]").map(&:text)).to all(start_with("Any"))
      expect(page.at_css("a.clear")).to be_nil
      get activity_path(type: [ "disks" ])
      expect(rows.size).to eq(1)
      get activity_path(tenant: "nowhere")
      expect(response).to redirect_to(activity_path)
      expect(flash[:alert]).to eq("There is no tenant nowhere.")
      get activity_path(type: "disks", status: "", instance: "", tenant: "")
      expect(response).to redirect_to("/activity?type=disks")
      follow_redirect!
      expect([ none, page.at_css("a.clear")["href"] ]).to eq([ "Nothing matches", "/activity" ])
    end

    it "pages 50 at a time, newer and older, keeping the filters" do
      changes = Array.new(ChangeList::PER_PAGE + 3) { |i| change!("resize", "vm#{i}") }
      get activity_path(type: "instances")
      expect(rows.size).to eq(ChangeList::PER_PAGE)
      older = page.at_css("a[rel=next]")["href"]
      expect(older).to start_with("/activity?before=").and include("type=instances")
      get older
      expect(links).to eq(changes.last(3).map { change_request_path(_1) })
      get page.at_css("a[rel=prev]")["href"]
      expect(links.first).to eq(change_request_path(changes.first))
    end

    it "reads a long list of finished changes in as many queries as a short one" do
      followed!("db-0", "succeeded")
      get activity_path
      few = queries { get activity_path }
      20.times { |i| followed!("vm#{i}", "succeeded") }
      expect(queries { get activity_path }).to eq(few)
    end

    it "reads those that failed, stopped or were tried again in as few, and filters them by status in as few" do
      add = lambda do |i|
        change!("resize", "a#{i}", state: "failed", merge_sha: "c" * 40, apply_run: run!("apply", state: "failed", parameters: { "change_request" => 0 }))
        followed!("b#{i}", "failed")
        followed!("c#{i}", "failed")
        run!("volumes", parameters: { "tenant" => "legacy/fleet", "instance" => "c#{i}" })
        change!("retire", "d#{i}", fleet_state: "retire_failed", fleet_host_id: i)
      end
      add.(0)
      paths = [ activity_path, activity_path(status: "needs_attention"), activity_path(status: "done") ]
      paths.each { get _1 }
      few = paths.map { |path| queries { get path } }
      (1..8).each { add.(_1) }
      expect(paths.map { |path| queries { get path } }).to eq(few)
      get activity_path(status: "needs_attention")
      expect(rows.size).to eq(27)
    end
  end

  describe "an address from before, when Activity listed runs" do
    it "opens the runs it named, a change's included, keeping its filters and its place" do
      failed = run!("apply", state: "failed", parameters: { "change_request" => change!("resize", "web-1").id })
      get "/activity?type=apply&state=failed&tenant=legacy%2Ffleet"
      expect(response).to redirect_to("/activity/other?show=every&state=failed&tenant=legacy%2Ffleet&type=apply")
      follow_redirect!
      expect(links).to eq([ run_path(failed) ])
      get "/activity?state=queued&before=2026-12-21T00:00:00.000000Z,5"
      expect(response.location).to include("/activity/other?").and include("before=", "state=queued", "show=every")
      get "/activity?project=fleet&type=plan"
      follow_redirect!
      expect(response).to redirect_to("/activity/other?show=every&tenant=legacy%2Ffleet&type=plan")
    end
  end

  describe "Checks and backups" do
    it "lists the runs that belong to no change, with what came of them, who started them, how long they took and when" do
      drift = run!(summary: "No changes. Nothing else to say.", started_at: now - 1.minute, finished_at: now - 19.seconds, created_at: now)
      failed = run!("restore_test", state: "failed", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1" }, started_at: now - 2.minutes, finished_at: now - 1.minute, created_at: now - 1.minute)
      RunLog.new(failed).console("Failed: Not enough free disk on db-1")
      asked = run!("backup_now", state: "queued", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1" }, actor: operator, created_at: now - 1.day)
      followed!("db-2", "failed")
      run!("apply", parameters: { "change_request" => ChangeRequest.last.id })
      get other_activity_path
      expect(links).to eq([ drift, failed, asked ].map { run_path(_1) })
      expect(rows.map { said(_1) }).to eq([
        [ "Checked for drift in fleet (Legacy)", "No changes", "Done 41 s", "Automatic", "16:40 UTC" ],
        [ "Couldn't restore a test copy of db-1's backup", "Not enough free disk on db-1", "Didn't finish 1 min", "Schedule", "16:39 UTC" ],
        [ "Back up db-1", nil, "Queued", "operator", "16:40 UTC" ]
      ])
      expect(days).to eq("Today" => 2, "Yesterday" => 1)
      expect(segments).to eq([ [ "All", "/activity/other", "true" ], [ "Under way1", "/activity/other?state=under_way", nil ], [ "Didn't finish1", "/activity/other?state=failed", nil ] ])
      get other_activity_path(state: "under_way")
      expect(links).to eq([ run_path(asked) ])
      expect(page.at_css("select#state option[selected]").text).to eq("Under way")
      get other_activity_path
      expect(page.at_css("nav[aria-label=Activity] a[aria-current=page]").text).to eq("Checks and backups")
      expect(page.css("select").to_h { [ _1["name"], _1.css("option").first.text ] })
        .to eq("show" => "Not part of a change", "tenant" => "Any tenant", "type" => "Any type", "instance" => "Any instance", "state" => "Any status")
      expect(page.css("select#state option").map(&:text)).to eq([ "Any status", "Under way", "Queued", "Running", "Done", "Didn't finish", "Cancelled" ])
      expect(page.css("select#type option").size).to eq(Runs.job_classes.size + 1)
      get other_activity_path(show: "every")
      expect(rows.size).to eq(6)
      expect(rows.filter_map { _1.at_css(".who small")&.text }).to include("Part of Create db-2")
    end

    it "has a tenant's interface run with its tenant's change only once that change recorded the step" do
      assign = -> { run!("tenant_assign", state: "failed", root: "shop", parameters: { "tenant" => "shop", "step" => "assign" }) }
      before = assign.call
      get other_activity_path
      expect(links).to eq([ run_path(before) ])
      apply = run!("apply", parameters: { "change_request" => 0 })
      create = change!("tenant", "x", root: "network", files: [ { "tenants" => { "tenant" => "shop", "step" => "create", "entries" => [] } } ], apply_run: apply)
      ChangeStep.create!(change_request: create, apply_run: apply, run: nil, name: "assign_interface", state: "follows", created_at: now - 1.second)
      Run.where(id: before.id).update_all(created_at: now - 1.minute)
      again = assign.call # from the tenant's page: it joins the change
      get other_activity_path
      expect(links).to eq([ run_path(before) ])
      get run_path(again)
      expect(page.at_css("#run_change a").text).to eq("Create tenant shop")
    end

    it "filters by type, state, instance and tenant, ignoring what it doesn't know" do
      instance("legacy/fleet", "db-1")
      plan = run!(created_at: now)
      failed = run!(state: "failed", created_at: now - 1.minute)
      named = run!("service_check", parameters: { "tenant" => "legacy/fleet", "instance" => "db-1" }, created_at: now - 2.minutes)
      other = run!(root: "legacy/shadetree", created_at: now - 3.minutes)
      { { type: "plan" } => [ plan, failed, other ], { type: "plan", state: "failed" } => [ failed ], { instance: "legacy/fleet/db-1" } => [ plan, failed, named ], { tenant: "legacy/shadetree" } => [ other ],
        { type: "nope", state: "nope", show: "nope" } => [ plan, failed, named, other ] }.each do |filters, expected|
        get other_activity_path(filters)
        expect(links).to eq(expected.map { run_path(_1) }), filters.inspect
      end
      get other_activity_path(state: "cancelled")
      expect([ none, page.at_css("a.clear")["href"] ]).to eq([ "Nothing matches", "/activity/other" ])
      get other_activity_path(state: "waiting_for_approval") # a state from before, offered only when asked for
      expect(page.at_css("select#state option[selected]").text).to eq("Waiting for approval")
      get other_activity_path(tenant: "nowhere")
      expect(response).to redirect_to(other_activity_path)
      get other_activity_path(type: "plan", show: "")
      expect(response).to redirect_to("/activity/other?type=plan")
    end

    it "says when there is nothing, and pages 50 at a time" do
      get other_activity_path
      expect(none).to eq("Nothing yet")
      runs = Array.new(RunList::PER_PAGE + 2) { |i| run!(created_at: now - i.minutes) }
      get other_activity_path(type: "plan")
      few = queries { get other_activity_path(type: "plan") }
      expect(few).to be < 40
      get page.at_css("a[rel=next]")["href"]
      expect(links).to eq(runs.last(2).map { run_path(_1) })
      expect(page.at_css("a[rel=prev]")["href"]).to start_with("/activity/other").and include("type=plan")
    end

    it "reads a long list of failed runs in as many queries as a short one" do
      failed = -> { RunLog.new(run!(state: "failed")).console("Failed: no") }
      failed.call
      get other_activity_path
      few = queries { get other_activity_path }
      10.times { failed.call }
      expect(queries { get other_activity_path }).to be <= few
    end
  end
end

require "rails_helper"

# The Overview (OVERVIEW-V2, FR-1.4; mockups overview-v2*.html): what needs the owner, his network, the room left and the
# newest changes, of every tenant.
RSpec.describe "Overview", :signed_in, type: :request do
  before { Heartbeat.beat!("worker") }

  def page = Nokogiri::HTML(response.body)

  def heading = page.css("main h1").map(&:text)

  # What needs him as read: [title, the line under it, the link's words, where it goes].
  def things = page.css("#needs_you a").map { |a| [ a.at_css("strong").text, a.at_css("small")&.text, a.at_css(".go").text, a["href"] ] }

  def bell_count = page.at_css(".bell-badge")&.text

  def change!(name, state: "waiting_for_approval", root: "shop", kind: "resize", title: "Resize #{name}", files: [ { "write" => { "name" => name } } ], **attributes)
    ChangeRequest.new(root:, title:, kind:, state:, files:, target_path: "tf-config/tenants/#{root}/instance_#{name}.tf", **ChangeRequest.requested_by(operator), **attributes)
                 .tap { _1.save!(validate: false) }
  end

  def services!(name, **) = InstanceService.find_by!(name:).update!(state: "generated", **)

  def checked!(name, tenant: "shop", state: "in_sync", at: Time.current, **)
    run = Run.create!(job_type: "service_check", parameters: {}, state: "succeeded", **Run.starter_columns(Audit::SYSTEM))
    ServiceCheck.create!(tenant:, name:, run:, state:, checked_at: at, **)
  end

  describe "the heading" do
    it "says that everything is running well only when all of it was checked, and lately" do
      get root_path
      expect(heading).to eq([ "Nothing needs you" ]) # there is nothing to run
      expect(page.at_css("title").text).to eq("Overview · Homelab Cloud")
      overview_tenant!("shop")
      web = overview_vm!("web-1", "shop")
      get root_path
      expect(heading).to eq([ "Everything is running well" ])
      expect(page.at_css("#needs_you, #unchecked, .bell-badge")).to be_nil

      said = lambda do
        get root_path
        [ *heading, page.at_css("#unchecked")&.text ]
      end
      missed = [ "Nothing needs you", "Not everything was checked lately on web-1." ]
      web.update!(observed_at: nil)
      expect(said.call).to eq(missed)
      web.update!(observed_at: 9.days.ago) # an old reading is no news: something to look into
      expect(said.call).to eq([ "1 thing needs you", nil ])
      expect(things.sole).to eq([ "web-1 hasn't been read lately", "Last read 9 days ago", "Look into it", instance_path(web) ])
      web.update!(observed_at: Time.current)
      row = InstanceService.find_by!(name: "web-1")
      row.update!(state: "generated", services: { "docker" => {} })
      expect(said.call).to eq(missed) # its services were never checked
      checked!("web-1")
      expect(said.call).to eq([ "Everything is running well", nil ])
      ServiceCheck.update_all(checked_at: 4.days.ago) # nor lately
      expect(said.call).to eq(missed)
      ServiceCheck.update_all(checked_at: Time.current)
      row.update!(services: { "postgres" => {}, "backup_agent" => {} })
      expect(said.call).to eq(missed) # its backups neither
      BackupCheck.create!(tenant: "shop", name: "web-1", kind: "status", state: "ok", summary: "Fine.", checked_at: 1.hour.ago)
      expect(said.call).to eq([ "Everything is running well", nil ])
      BackupCheck.update_all(checked_at: 4.days.ago)
      expect(said.call).to eq(missed)
      BackupCheck.update_all(checked_at: 1.hour.ago)
      SizeSample.update_all(taken_at: 1.week.ago)
      expect(said.call).to eq(missed)
      SizeSample.update_all(taken_at: Time.current)
      Volume.create!(tenant: "shop", instance_name: "web-1", name: "data", address: "vsphere_virtual_disk.data", path: "volumes/web-1/data.vmdk", observed_at: Time.current)
      expect(said.call).to eq(missed) # a volume of its never measured
      SizeSample.create!(tenant: "shop", name: "web-1", kind: "filesystem", subject: "/srv/data", bytes: 1, capacity: 100, taken_at: SizeSample.maximum(:taken_at))
      expect(said.call).to eq([ "Everything is running well", nil ])
      row.destroy!
      expect(said.call).to eq(missed)

      Heartbeat.beat!("worker", now: 10.minutes.ago)
      expect(said.call).to eq([ "1 thing needs you", nil ]) # the worker, which the list has
      change!("web-1")
      expect(said.call).to eq([ "2 things need you", nil ])
      Heartbeat.beat!("worker")
      expect(said.call).to eq([ "1 thing needs you", missed.last ])
    end

    # QA-WORKER-DOWN: /health's limit, which a deploy never reaches.
    it "has the worker before all else, red, after 3 minutes without it, until it beats again" do
      freeze_time
      overview_tenant!("shop")
      overview_vm!("web-1", "shop")
      down = [ "The console's worker isn't running", "Nothing runs until you start it on the console's instance", "Open", instances_path ]
      Heartbeat.beat!("worker", now: 179.seconds.ago)
      get root_path
      expect([ heading.sole, bell_count ]).to eq([ "Everything is running well", nil ])
      Heartbeat.beat!("worker", now: 3.minutes.ago)
      get root_path
      expect([ heading.sole, bell_count, things ]).to eq([ "1 thing needs you", "1", [ down ] ])

      failed = change!("web-1", state: "failed", merge_sha: "c" * 40)
      waiting = change!("web-2")
      overview_tenant!("op-works", posture: "protected")
      console = overview_vm!("console", "op-works")
      Heartbeat.delete_all # never heard from
      get root_path
      expect([ heading.sole, bell_count ]).to eq([ "3 things need you", "3" ])
      expect(things.map(&:last)).to eq([ instance_path(console), change_request_path(failed), change_request_path(waiting) ])
      expect(page.at_css("#needs_you .q")["class"]).to eq("q bad")
      expect(page.at_css("details.bell a.bell-item").text.squish).to eq("Failure: #{down[0]} #{down[1]} Open")
      expect(page.at_css("details.bell .bell-group h3").text).to eq("The console (1)")

      Heartbeat.beat!("worker")
      get root_path
      expect([ heading.sole, bell_count ]).to eq([ "2 things need you", "2" ])
      expect(page.text).not_to include("worker isn't running")
    end

    it "says which checks failed the last time, which the bell leaves to the alerts" do
      overview_tenant!("shop")
      overview_vm!("web-1", "shop")
      overview_vm!("db-1", "shop")
      said = lambda do
        get root_path
        expect(bell_count).to be_nil
        [ heading.sole, page.at_css("#unchecked")&.text ]
      end
      check = lambda do |type, state = "failed", root: "shop", **parameters|
        Run.create!(job_type: type, root:, parameters:, state:, failure_reason: ("error" if state == "failed"), finished_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
      end
      well = [ "Everything is running well", nil ]
      failed = ->(words) { [ "Nothing needs you", "The last #{words} failed." ] }

      check.("size_check", tenant: "shop", instance: "web-1")
      expect(said.call).to eq(failed.("size check of web-1"))
      check.("size_check", tenant: "shop", instance: "db-1")
      expect(said.call).to eq(failed.("size checks of web-1 and db-1"))
      check.("size_check", "running", tenant: "shop", instance: "db-1").update!(finished_at: nil, heartbeat_at: Time.current)
      expect(said.call).to eq(failed.("size checks of web-1 and db-1")) # one under way hasn't passed yet
      %w[web-1 db-1].each { check.("size_check", "succeeded", tenant: "shop", instance: _1) }
      check.("size_check", tenant: "shop", instance: "gone")
      expect(said.call).to eq(well)

      { "service_check" => "services check", "postgres_read" => "PostgreSQL read", "backup_check" => "backup check" }.each do |type, words|
        check.(type, tenant: "shop", instance: "db-1")
        expect(said.call).to eq(well), type # it has nothing of the kind any more
        services!("db-1", services: { "postgres" => {}, "backup_agent" => {} })
        ServiceCheck.where(name: "db-1").delete_all
        BackupCheck.delete_all
        checked!("db-1").update!(checked_at: 1.hour.ago)
        BackupCheck.create!(tenant: "shop", name: "db-1", kind: "status", state: "ok", summary: "Fine.", checked_at: 1.hour.ago)
        read = PostgresRead.find_or_initialize_by(tenant: "shop", name: "db-1").tap { _1.update!(read_at: 1.hour.ago) }
        expect(said.call).to eq(failed.("#{words} of db-1"))
        check.(type, "succeeded", tenant: "other", instance: "db-1", root: "analytics") # another tenant's
        expect(said.call).to eq(failed.("#{words} of db-1"))
        newest = { "service_check" => ServiceCheck, "backup_check" => BackupCheck }.fetch(type, nil)
        newest ? newest.where(name: "db-1").update_all(checked_at: 1.minute.from_now) : read.update!(read_at: 1.minute.from_now)
        expect(said.call).to eq(well), "#{type}: a newer result" # whatever recorded it, such as an install
        newest ? newest.where(name: "db-1").update_all(checked_at: 1.hour.ago) : read.update!(read_at: 1.hour.ago)
        check.(type, "succeeded", tenant: "shop", instance: "db-1")
        expect(said.call).to eq(well)
        InstanceService.find_by!(name: "db-1").update!(state: "none", services: {})
      end

      family!("ubuntu2604", enabled: false)
      check.("image_build", root: nil, image: "ubuntu2604")
      expect(said.call).to eq(well)
      check.("image_build", root: nil, image: "debian13")
      expect(said.call).to eq(failed.("image build of Debian 13"))
      check.("image_build", "succeeded", root: nil, image: "debian13")
      cloudflare = Integration.for("cloudflare").tap { _1.update!(settings: { "zones" => "example.net" }, credential_box: "box", credential_set_at: 1.day.ago, last_checked_at: Time.current, last_check_state: "failed") }
      expect(cloudflare).to be_set_up
      expect(said.call).to eq([ "Nothing needs you", "The connection test of Cloudflare failed less than a minute ago." ])
      expect(page.at_css("#unchecked a")["href"]).to eq(edit_integration_path("cloudflare"))
      cloudflare.update!(credential_box: nil, credential_set_at: nil) # not set up any more
      expect(said.call).to eq(well)
      cloudflare.update!(credential_box: "box", credential_set_at: Time.current + 1.second) # a new credential, not tested yet
      expect(said.call).to eq(well)
    end

    it "says nothing of a failed check of an instance that was made again under its name since" do
      overview_tenant!("shop")
      web = overview_vm!("web-1", "shop")
      Run.create!(job_type: "size_check", root: "shop", parameters: { tenant: "shop", instance: "web-1" }, state: "failed", failure_reason: "error", created_at: 2.days.ago, finished_at: 2.days.ago, **Run.starter_columns(Audit::SYSTEM))
      SizeSample.update_all(taken_at: 3.days.ago + 1.hour)
      get root_path
      expect(page.at_css("#unchecked").text).to eq("The last size check of web-1 failed.")
      change!("web-1", kind: "request", state: "applied", merge_sha: "c" * 40, merged_at: 1.day.ago).update_columns(target_path: web.instance_file)
      get root_path
      expect(page.at_css("#unchecked")).to be_nil
    end

    it "leaves a failed connection test out once the integration did its work since, each by runs that need it" do
      overview_tenant!("shop")
      overview_vm!("web-1", "shop")
      no_answer = { "ok" => false, "text" => "esxi.lan didn't answer within 10 seconds", "unreachable" => true }
      found = [ { "ok" => true, "text" => "Reached it" }, no_answer ]
      said = -> { (Integration::WORK.keys + [ "fleet_cmdb" ]).reject { Integration.new(provider: _1, last_checked_at: 1.hour.ago, last_check_state: "failed", check_results: found).worked_since_test? } }
      run = ->(type, root, at: Time.current, state: "succeeded") { Run.create!(job_type: type, root:, parameters: {}, state:, failure_reason: ("error" if state == "failed"), created_at: at, **Run.starter_columns(Audit::SYSTEM)) }
      all = Integration::WORK.keys + [ "fleet_cmdb" ]
      expect(said.call).to eq(all)
      run.("alias_sync", nil, at: 2.hours.ago) # before the test
      run.("alias_sync", nil, state: "failed")
      expect(said.call).to eq(all)
      { [ "alias_sync", nil ] => %w[opnsense], [ "plan", "host" ] => %w[vsphere_network github_app state_bucket], [ "plan", "analytics" ] => [], [ "plan", "shop" ] => %w[vsphere cloudflare],
        [ "size_check", "shop" ] => %w[vm_access], [ "backup_check", "shop" ] => %w[backup_bucket] }.each do |(type, root), proved|
        run.(type, root)
        expect(said.call).to eq(all -= proved), "#{type} of #{root}" # a plan of a tenant without instances reaches neither vSphere nor Cloudflare
      end
      Instance.update_all(fleet_read_at: Time.current)
      expect(said.call).to eq([])
      missing = { "ok" => false, "text" => "Lacks privileges Terraform needs: Network.Assign" } # as every result from before they said which it was
      found = [ missing ]
      expect(said.call).to eq(Integration::WORK.keys + [ "fleet_cmdb" ]) # a plan that succeeded says nothing about it
      found = [ missing, no_answer ]
      expect(said.call).to eq(Integration::WORK.keys + [ "fleet_cmdb" ])
      found = [ missing.merge("optional" => true), no_answer ]
      expect(said.call).to eq([])
      expect(Integration.new(provider: "vsphere", check_results: [ no_answer ])).not_to be_worked_since_test # never tested
    end

    it "counts what the bell counts, on every state" do
      overview_tenant!("shop")
      (1..11).each do |i|
        change!("web-#{i}")
        get root_path
        expect([ heading.sole.to_i, bell_count.to_i, page.css(".bell-item").size ]).to eq([ i, i, i ])
      end
    end
  end

  describe "what needs him" do
    it "has failures first, then approvals, then what can wait, each with where it is acted on" do
      overview_tenant!("shop")
      new_tenant!("media", posture: "private", state: "awaiting_assignment")
      web, db, cache = %w[web-1 db-1 cache-1].map { overview_vm!(_1, "shop") }
      waiting = change!("web-1")
      failed = change!("db-1", state: "failed", merge_sha: "c" * 40, failure: "Terraform exited 1")
      services!("db-1", services: { "postgres" => {} })
      checked!("db-1")
      cache.update!(power_state: "off")
      run = Run.create!(job_type: "alias_sync", parameters: {}, state: "failed", failure_reason: "error", finished_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
      web.update!(drift: [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ])
      get root_path
      expect(things).to eq([
        [ "Resize db-1 didn't finish", "shop", "Look into it", change_request_path(failed) ],
        [ "Couldn't read the firewall's aliases", "The worker hit an error", "Look into it", run_path(run) ],
        [ "cache-1 is off", "shop", "Look into it", instance_path(cache) ],
        [ "Resize web-1", "shop", "Review", change_request_path(waiting) ],
        [ "Finish setting up media", "Its network interface needs you", "Assign", tenant_path("media", anchor: "assign") ],
        [ "db-1 has no backup", "Its database isn't copied anywhere", "Set up", instance_path(db, tab: "postgres", anchor: "backups") ],
        [ "web-1 was changed outside the console", "1 difference", "Look into it", instance_path(web, tab: "overview", anchor: "drift_heading") ]
      ])
      expect(page.css("#needs_you .q").map { _1["class"].split.last }).to eq(%w[bad bad bad wait warn warn warn])
      expect(page.css("#needs_you .q .sr-only").map(&:text).uniq).to eq([ "Failure: ", "Warning: " ])
    end

    # Every trouble an instance can have, alone and shared.
    it "says each trouble of an instance, and those with the same in one row that leads to them" do
      overview_tenant!("shop")
      drift = [ { "kind" => "outside", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" } ]
      full = ->(name, percent) { SizeSample.where(name:).update_all(bytes: 40.gigabytes * percent / 100) }
      agent = ->(name, liveness) { services!(name, services: { "fleet_agent" => {} }) && checked!(name) && Instance.find_by!(name:).update!(fleet_liveness: liveness) }
      policy = { "postgres" => {}, "backup_agent" => {} }
      backup = ->(name, kind, state) { services!(name, services: policy) && checked!(name) && BackupCheck.create!(tenant: "shop", name:, kind:, state:, summary: "It said so.", checked_at: Time.current) }
      all, attention = instances_path, instances_path(show: "attention")
      troubles = {
        [ "%s is off", "2 instances are off", instances_path(show: "stopped") ] => ->(name) { Instance.find_by!(name:).update!(power_state: "off") },
        [ "%s is suspended", "2 instances are suspended", attention ] => ->(name) { Instance.find_by!(name:).update!(power_state: "suspended") },
        [ "%s's state isn't known", "The state of 2 instances isn't known", attention ] => ->(name) { Instance.find_by!(name:).update!(power_state: nil) },
        [ "%s isn't created yet", "2 instances aren't created yet", attention ] => ->(name) { Instance.find_by!(name:).update!(in_state: false) },
        [ "%s isn't in git any more", "2 instances aren't in git any more", attention ] => ->(name) { Instance.find_by!(name:).update!(in_git: false) },
        [ "%s hasn't been read lately", "2 instances haven't been read lately", all ] => ->(name) { Instance.find_by!(name:).update!(observed_at: 4.days.ago) },
        [ "%s was changed outside the console", "2 instances were changed outside the console", attention ] => ->(name) { Instance.find_by!(name:).update!(drift:) },
        [ "%s isn't as it should be", "2 instances aren't as they should be", attention ] => ->(name) { Instance.find_by!(name:).update!(drift: drift.map { _1.merge("kind" => "unapplied") }) },
        [ "%s's disk is filling up", "2 instances' disks are filling up", disks_path(show: "full") ] => ->(name) { full.(name, 85) },
        [ "%s is almost out of disk", "2 instances are almost out of disk", disks_path(show: "full") ] => ->(name) { SizeSample.create!(tenant: "shop", name:, kind: "filesystem", subject: "/", bytes: 10.gigabytes, capacity: 40.gigabytes, taken_at: 10.days.ago) && full.(name, 90) && SizeSample.where(name:).order(:taken_at).first.update!(bytes: 20.gigabytes) },
        [ "%s's services were edited by hand", "The services of 2 instances were edited by hand", attention ] => ->(name) { InstanceService.find_by!(name:).update!(state: "edited", services: {}) },
        [ "%s's services couldn't be checked", "The services of 2 instances couldn't be checked", attention ] => ->(name) { services!(name, services: { "docker" => {} }) && checked!(name, state: "failed") },
        [ "%s's services are out of step", "The services of 2 instances are out of step", attention ] => ->(name) { services!(name, services: { "docker" => {} }) && checked!(name, state: "drifted", changed_tasks: 3) },
        [ "%s's fleet agent is offline", "2 fleet agents are offline", attention ] => ->(name) { agent.(name, "offline") },
        [ "%s's fleet agent hasn't reported lately", "2 fleet agents haven't reported lately", attention ] => ->(name) { agent.(name, "stale") },
        [ "%s has no backup", "2 databases have no backup", all ] => ->(name) { services!(name, services: { "postgres" => {} }) && checked!(name) },
        [ "%s has no backup yet", "2 databases have no backup yet", attention ] => ->(name) { backup.(name, "status", "waiting") },
        [ "Backups of %s need attention", "Backups of 2 instances need attention", attention ] => ->(name) { backup.(name, "status", "problem") },
        [ "Backup check of %s failed", "2 backup checks failed", attention ] => ->(name) { backup.(name, "status", "failed") },
        [ "Restore test of %s failed", "2 restore tests failed", all ] => ->(name) { backup.(name, "restore_test", "failed") }
      }
      expect(troubles.size).to eq(NeedsYouHelper::TROUBLES.size)
      troubles.each do |(one, several, path), make|
        [ BackupCheck, ServiceCheck, SizeSample, InstanceService, Instance ].each(&:delete_all)
        %w[web-1 web-2].each { overview_vm!(_1, "shop") }
        make.("web-1")
        get root_path
        expect(things.map(&:first)).to eq([ format(one, "web-1") ])
        make.("web-2")
        get root_path
        expect(things).to eq([ [ several, "web-1 and web-2", "See them", path ] ])
      end
      %w[web-3 web-4 web-5].each { overview_vm!(_1, "shop") && troubles.values.last.(_1) }
      get root_path
      expect(things.sole[1]).to eq("web-1, web-2, web-3, web-4, and web-5") # its list shows every instance
      %w[web-1 web-2 web-3 web-4 web-5].each { |name| BackupCheck.where(name:).delete_all && Instance.find_by!(name:).update!(power_state: "off") }
      BackupCheck.create!(%w[web-1 web-2 web-3 web-4 web-5].map { { tenant: "shop", name: _1, kind: "status", state: "ok", summary: "Fine.", checked_at: Time.current } })
      get root_path
      expect(things.sole[1]).to eq("web-1, web-2, web-3 and 2 more")
      InstanceService.update_all(state: "edited", services: { "postgres" => {} })
      get root_path
      expect(things.map(&:first)).to eq([ "5 instances are off", "The services of 5 instances were edited by hand" ]) # what they back up isn't the console's to say
    end

    # From the review of the Tenants list: a step of his was hidden behind "Setting up" or "Deleting".
    it "has each step of a tenant that only he can take, once, and none while the worker is at it" do
      shop = new_tenant!("shop", state: "deleting", interface_identifier: "opt9")
      change = ChangeRequest.new(root: "network", kind: "tenant", title: "Tenant shop: remove its rules", state: "applied", merge_sha: "c" * 40, merged_at: 1.hour.ago, target_path: Generated::TenantsFile::PATH,
                                 files: [ { "tenants" => { "tenant" => "shop", "step" => "drop", "entries" => [ { "tenant" => "shop", "interface" => nil } ] } } ], **ChangeRequest.requested_by(operator))
      change.save!(validate: false)
      shop.update!(delete_change_request: change, note: "OPNsense refused it")
      run = Run.create!(job_type: "tenant_unassign", root: "shop", parameters: { "tenant" => "shop", "step" => "unassign" }, state: "failed", failure_reason: "error", finished_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
      here = tenant_path("shop", tab: "settings", anchor: "delete")
      get root_path
      expect(things).to eq([ [ "Tenant shop waits for you", "Unassign its interface", "Open", here ] ])
      expect(page.at_css(".bell-item").text.squish).to eq("Warning: Tenant shop: unassign its interface shop Open")
      shop.update!(note: nil)
      get root_path
      expect(things).to eq([ [ "Tenant shop waits for you", "Continue deleting it", "Open", here ] ])
      run.update_columns(state: "running", failure_reason: nil, finished_at: nil)
      get root_path
      expect(things).to eq([])
    end

    it "says what a deletion waits for, and leaves out one that only waits for another tenant" do
      old = new_tenant!("old", state: "deleting", interface_identifier: "opt9")
      mail = new_tenant!("mail", state: "creating")
      get root_path
      expect(things).to eq([])
      overview_vm!("late", "old") # his to deal with first
      get root_path
      here = tenant_path("old", tab: "settings", anchor: "delete")
      expect(things).to eq([ [ "Tenant old: can't go on deleting it yet", "late is in tenant old, or on the way there: retire it first.", "Open", here ] ])
      expect(page.at_css(".bell-item").text.squish).to include("Tenant old: can't go on deleting it yet", "retire it first.")
      get tenants_path
      statuses = -> { page.css(".tn").to_h { [ _1.at_css("strong").text, _1.at_css(".stt").text.squish ] } }
      expect(statuses.call["old"]).to eq("Can't go on deleting it yet late is in tenant old, or on the way there: retire it first.")
      Instance.delete_all
      get tenants_path
      expect(statuses.call["old"]).to eq("Waiting for tenant mail Tenant mail is being created: one tenant at a time.")
      get tenant_path("old")
      expect(page.at_css(".ask strong").text).to eq("Waiting for tenant mail")
      mail.destroy!
      get root_path
      expect(things).to eq([ [ "Tenant old waits for you", "Continue deleting it", "Open", here ] ])
    end

    it "keeps two stopped deletions that wait for each other: neither goes on without him" do
      %w[mail old].each { |name| new_tenant!(name, state: "deleting", interface_identifier: "opt#{name.size}") }
      get root_path
      expect(things).to eq([ [ "Tenant mail: waiting for tenant old", "Tenant old is being deleted: one tenant at a time.", "Open", tenant_path("mail", tab: "settings", anchor: "delete") ],
                             [ "Tenant old: waiting for tenant mail", "Tenant mail is being deleted: one tenant at a time.", "Open", tenant_path("old", tab: "settings", anchor: "delete") ] ])
      expect(page.css(".bell-item").size).to eq(2)
      Run.create!(job_type: "tenant_unassign", parameters: { "tenant" => "mail", "step" => "unassign" }, root: "mail", state: "running", heartbeat_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
      get root_path
      expect(things).to eq([]) # mail goes on by itself
    end

    it "leads to the change that can still be planned again, not to clearing its tenant, and to a tenant that isn't ready yet" do
      shop = new_tenant!("shop", state: "creating")
      rules = change!("x", root: "network", kind: "tenant", state: "failed", title: "Tenant shop: rules", pr_number: 7, approved_at: 1.hour.ago, failure: "GitHub didn't answer",
                      files: [ { "tenants" => { "tenant" => "shop", "step" => "assign", "entries" => [] } } ]).tap { _1.update_columns(target_path: Generated::TenantsFile::PATH) }
      shop.update!(assign_change_request: rules)
      expect(rules).to be_plan_again
      get root_path
      expect(things.map { _1.values_at(2, 3) }).to eq([ [ "Look into it", change_request_path(rules) ] ])
      expect(page.css(".bell-item").map { [ _1.at_css(".bell-go").text, _1["href"] ] }).to eq([ [ "Try again", change_request_path(rules) ] ])
      rules.update_columns(state: "rejected")
      get root_path
      expect(things).to eq([ [ "Tenant shop waits for you", "Its setup stopped: clear it", "Open", tenant_path("shop", tab: "settings", anchor: "delete") ] ])

      shop.update!(state: "ready", assign_change_request: nil, root_written: false)
      get root_path
      expect(things).to eq([ [ "Tenant shop isn't ready yet", "Prepare it for instances", "Open", tenant_path("shop", anchor: "root_heading") ] ])
      root = change!("y", root: "shop", kind: "tenant_root", state: "applying", title: "Write shop's root", approved_plan_hash: "h")
      shop.update!(root_change_request: root)
      get root_path
      expect(things).to eq([]) # on its way
      root.update_columns(state: "failed", pr_number: 8, approved_at: 1.hour.ago, failure: "GitHub didn't answer")
      expect(root).to be_plan_again
      get root_path
      expect(things.map { _1.values_at(2, 3) }).to eq([ [ "Look into it", change_request_path(root) ] ]) # not Prepare it for instances too
    end

    it "names the tenant whose last rule a change takes away" do
      overview_tenant!("shop")
      change!("x", root: "network", kind: "access", title: "Remove a rule in shop", files: [ { "delete" => Generated::TenantAccessFile.path_for("shop") } ]).update_columns(target_path: Generated::TenantAccessFile.path_for("shop"))
      get root_path
      expect(things.sole[1]).to eq("shop")
      expect(page.at_css("section[aria-labelledby=recent_heading] small").text).to eq("shop")
    end

    it "shows eight and leads to the rest, and four on a phone" do
      overview_tenant!("shop")
      more = -> { page.css(".more").to_h { [ _1["class"].split.last, [ _1.text, _1["href"] ] ] } }
      changes = Array.new(4) { change!("web-#{_1}") }
      get root_path
      expect(more.call).to eq({})
      changes += Array.new(4) { change!("db-#{_1}") }
      get root_path
      expect([ things.size, more.call ]).to eq([ 8, { "phone" => [ "Show 4 more", "/?show=all" ] } ])
      changes += Array.new(3) { change!("app-#{_1}") }
      get root_path
      expect([ things.size, more.call ]).to eq([ 8, { "wide" => [ "Show 3 more", "/?show=all" ], "phone" => [ "Show 7 more", "/?show=all" ] } ])
      get root_path(show: "all")
      expect(things.map(&:last)).to eq(changes.map { change_request_path(_1) })
      expect(more.call).to eq({})
      expect(page.at_css(".needs.all")).to be_present
    end
  end

  describe "the network" do
    def drawn = page.css(".stage .nd").map { _1.text.squish }

    it "draws the tenants by posture with their places, and says in words what the lines do" do
      sample_network!
      get root_path
      expect(page.css(".stage h3").map { _1.text.squish }).to eq(%w[Public Protected Private])
      expect(drawn).to include("shopcache-1, db-1, web-1 and 2 more Reaches payments on 5432. Reached by identity on 443", "mediaNo instances yet", "Legacylb, proxy-1 Reaches build on 22")
      card = page.css(".stage .nd").find { _1.at_css("strong").text == "shop" }
      expect([ card["href"], card.at_css(".slots")["aria-label"], card.css(".slots i").size ]).to eq([ tenant_path("shop"), "5 of 13 places used: 5 running", 13 ])
      legacy = page.css(".stage .nd").find { _1.at_css("strong").text == "Legacy" }
      expect([ legacy["href"], legacy.at_css(".slots")["aria-label"], legacy.css(".slots i").size ]).to eq([ legacy_tenant_path("platform"), "2 instances: 2 running", 2 ])
      expect(page.css(".stage .pts text").map(&:text)).to match_array(%w[5432 443 443 443 22])
      expect(page.css(".stage > g:not(.own)").map { _1["aria-hidden"] }).to all(eq("true"))
      # Each card's own lines come right after it, for pointing at it.
      shop = page.css(".stage .at").find { _1.at_css("strong").text == "shop" }
      expect(shop.next_element["class"]).to eq("own")
      expect(shop.next_element.css("path").size).to eq(2)
      expect(page.css(".cards .band").map { |band| [ band.at_css("h3").text.squish, band.css("li").size ] }).to eq([ [ "Public", 3 ], [ "Protected", 3 ], [ "Private", 1 ] ])
      expect(page.css(".cards .co").map(&:text)).to include("Reaches payments on 5432. Reached by identity on 443")
      expect(response.body).not_to match(/<[^>]+ style=/) # the page's CSP takes none
    end

    it "keeps an empty posture, and shows cards alone when there is too much to draw" do
      overview_tenant!("shop")
      get root_path
      expect(page.css(".stage p").map(&:text)).to eq([ "No tenants" ] * 2)
      expect(page.css(".cards .band > p").map(&:text)).to eq([ "No tenants" ] * 2)
      6.times { overview_tenant!("team-#{_1}") }
      overview_vm!("old", "legacy/platform", network: nil)
      get root_path
      expect(page.at_css(".stage, .net.drawn")).to be_nil
      expect(page.css(".cards li").size).to eq(7)
      expect(page.at_css(".unplaced").text).to eq("Not shown, as its network isn't read yet: old.")
    end
  end

  describe "capacity and activity" do
    it "says what is reserved, or that the totals aren't set" do
      get root_path
      expect(page.at_css("section[aria-labelledby=capacity_heading] .none").text).to eq("Set the host's totals to see how much room is left.")
      HostCapacity.create!(vcpus: 96, memory_gb: 256, disk_gb: 4096, set_by_label: "operator@example.com")
      overview_tenant!("shop")
      overview_vm!("db-1", "shop", num_cpus: 56, memory_mb: 116 * 1024, disk_gb: 1740)
      get root_path
      meters = page.css("section[aria-labelledby=capacity_heading] li")
      expect(meters.map { _1.text.squish }).to eq([ "vCPU 58% 56 of 96 vCPU", "Memory 45% 116 of 256 GB", "Disk 42% 1,740 of 4,096 GB" ])
      expect(meters.last.at_css("svg")["aria-valuetext"]).to eq("1,740 of 4,096 GB, 42%")
    end

    it "shows the five newest changes as their pages say them, and refreshes when runs, steps or instances change" do
      get root_path
      recent = -> { page.css("section[aria-labelledby=recent_heading] li").map { |li| [ li.at_css(".k")["class"], li.at_css("strong").text, li.at_css("small").text, li.at_css("time").text, li.at_css("a")["href"] ] } }
      expect(page.at_css("section[aria-labelledby=recent_heading] .none").text).to eq("No changes yet.")
      overview_tenant!("shop")
      Run.create!(job_type: "plan", parameters: { "root" => "shop" }, root: "shop", **Run.starter_columns(Audit::SYSTEM)) # belongs to no change
      travel_to(Time.utc(2026, 12, 23, 12)) do
        Heartbeat.beat!("worker")
        changes = [ change!("web-1", state: "applied", created_at: 8.minutes.ago), change!("web-2", state: "applying", approved_plan_hash: "h", created_at: 2.hours.ago), change!("web-3", created_at: 3.hours.ago),
                    change!("web-4", state: "failed", merge_sha: "c" * 40, created_at: 4.hours.ago), change!("web-5", state: "rejected", created_at: 3.days.ago), change!("web-6", state: "applied", created_at: 4.days.ago) ]
        get root_path
        expect(recent.call).to eq([
          [ "k ok", "Resized web-1", "shop", "8 minutes ago", change_request_path(changes[0]) ], [ "k run", "Resizing web-2", "shop", "about 2 hours ago", change_request_path(changes[1]) ],
          [ "k wait", "Resize web-3", "shop", "about 3 hours ago", change_request_path(changes[2]) ], [ "k bad", "Resize web-4 didn't finish", "shop", "about 4 hours ago", change_request_path(changes[3]) ],
          [ "k off", "Resize web-5", "shop", "20 Dec", change_request_path(changes[4]) ]
        ])
      end
      expect(page.css("turbo-cable-stream-source").size).to eq(3)
      expect(page.at_css("meta[name='turbo-refresh-method']")["content"]).to eq("morph")
      expect(page.at_css("meta[name='turbo-refresh-scroll']")["content"]).to eq("preserve")
    end
  end

  it "reads it all in as many queries, however many tenants, instances, rules and things to do" do
    queries = lambda do
      count = 0
      ActiveSupport::Notifications.subscribed(->(*, payload) { count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }, "sql.active_record") { get root_path } # the query cache's too
      count
    end
    add = lambda do |i|
      overview_tenant!("team-#{i}", posture: Tenants::POSTURES[i % 2])
      overview_vm!("web-#{i}", "team-#{i}", power_state: "off")
      overview_vm!("old-#{i}", "legacy/platform", network: "protected")
      inbound!("team-#{i}", "web-#{i}", "443", [ "instance", "old-#{i}" ], *([ [ "tenant", "team-#{i - 1}" ] ] if i.positive?))
      change!("web-#{i}", root: "team-#{i}")
    end
    [ 0, 1 ].each(&add)
    queries.call
    few = queries.call
    (2..9).each(&add)
    expect(queries.call).to eq(few)
  end
end

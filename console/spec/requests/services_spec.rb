require "rails_helper"

# Services (P4-INSTALL, FR-4.2, AC-4.2, AC-4.3): an instance's services with Check now, and Settings → Service secrets.
# There is no /services page: services are managed on each instance's page (owner, 2026-12-17).
RSpec.describe "Services", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let!(:fleet) { Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true) }
  let!(:sandbox) { Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true) }

  def page = Nokogiri::HTML(response.body)

  def record(name, state: "generated", services: {}, problem: nil)
    InstanceService.create!(tenant: "legacy/fleet", name:, state:, services:, problem:, commit_sha: "a" * 40, synced_at: Time.current)
  end

  def checked(name, state, changed = nil)
    run = Run.create!(job_type: "service_check", parameters: { "tenant" => "legacy/fleet", "instance" => name }, root: "legacy/fleet", state: "succeeded", **Run.starter_columns(operator))
    ServiceCheck.create!(tenant: "legacy/fleet", name:, run:, state:, changed_tasks: changed, checked_at: Time.current)
  end

  def vm_access!
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }
  end

  describe "an instance's services" do
    it "shows what main has as installed cards, the latest check, and secret inputs by name only on the service's tab" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      record("fleet", services: { "docker" => {}, "postgres" => { "app_user" => "cmdb", "app_databases" => [ "cmdb_production", "cmdb_cache" ], "app_password" => { "secret" => "CMDB_DB" } } })
      check = checked("fleet", "failed")
      get instance_path(fleet, tab: "services")
      section = page.at_css("section[aria-labelledby=services_heading]").text
      expect(section).to include("Check failed", "Checks and installs need Instance access")
      expect(page.at_css("a[href='#{run_path(check.run)}']")).to be_present
      expect(page.css("li.c-sv").map { [ _1.at_css("strong").text, _1.at_css(".stt > span:last-child").children.first.text.strip ] })
        .to eq([ %w[Docker Installed], %w[PostgreSQL Installed], [ "Cloudflare Access", "Not offered" ], [ "GitHub Actions runner", "Not offered" ], [ "Cloudflare Tunnel", "Available" ],
                 %w[Plausible Available], [ "Fleet agent", "Available" ] ])
      get instance_path(fleet, tab: "postgres")
      about = page.at_css("section[aria-labelledby=about_heading]").text.squish
      expect(about).to include("postgres, version 1", "cmdb_production, cmdb_cache", "secret CMDB_DB", "Check failed")
    end

    it "says when nothing is recorded, when the file isn't the console's, and when there are no checks" do
      get instance_path(fleet, tab: "services")
      expect(page.text).to include("Press Refresh on Instances to read what can be installed")
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      get instance_path(fleet, tab: "services")
      expect(page.text).to include("Not read yet", "Its services are read with the next refresh.")
      record("fleet", state: "edited", problem: "not a file the console generated, or edited since")
      get instance_path(fleet, tab: "services")
      expect(page.text).to include("Its services were edited by hand", "instance_fleet.services.yml: not a file the console generated")
      record("sandbox", state: "generated", services: { "docker" => {} })
      vm_access!
      get instance_path(sandbox, tab: "services")
      expect(page.text).to include("Not checked yet")
      expect(page.text).not_to include("Checks and installs need Instance access")
    end

    it "starts a check with Check now, once, and only with VM access set up and services to check" do
      post check_services_instance_path(fleet)
      expect(flash[:alert]).to eq("Set up Instance access in Settings, Integrations first.")
      vm_access!
      post check_services_instance_path(fleet)
      expect(flash[:alert]).to eq("fleet has no services to check.")
      record("fleet", services: { "docker" => {} })
      expect { post check_services_instance_path(fleet) }.to change(Run, :count).by(1)
      expect(Run.last.parameters).to eq("tenant" => "legacy/fleet", "instance" => "fleet")
      expect { post check_services_instance_path(fleet) }.not_to change(Run, :count)
      get instance_path(fleet, tab: "services")
      expect(page.at_css("form[action='#{check_services_instance_path(fleet)}'] button")).to satisfy { [ _1.text, _1.key?("disabled") ] == [ "Checking…", true ] }
    end
  end

  # Check now's feedback (owner, 2026-12-17): when the check ran, as "N ago" with the exact time on hover; while a check
  # is on its way, Checking and its run instead of the result it replaces, until it ends and the page shows the new one.
  describe "Check now feedback" do
    def head = page.at_css("#services_check")

    # What the Overview's Health card says of its services.
    def health
      get instance_path(fleet)
      page.at_css("#health_services .ht small")
    end

    before do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      record("fleet", services: { "docker" => {} })
      vm_access!
    end

    it "says when the check ran as relative time, with the exact time on hover" do
      check = travel_to(Time.utc(2026, 12, 17, 10, 0)) { checked("fleet", "in_sync") }
      travel_to(Time.utc(2026, 12, 17, 12, 5)) { get instance_path(fleet, tab: "services") }
      link = head.at_css("#services_check_run")
      expect(link.text.squish).to eq("Checked about 2 hours ago")
      expect(link["href"]).to eq(run_path(check.run))
      expect(link.at_css("time").to_h).to include("datetime" => "2026-12-17T10:00:00Z", "title" => "17 Dec 10:00 UTC")
      expect(head.text).to include("As they should be")
      travel_to(Time.utc(2026, 12, 17, 12, 5)) { expect(health.text).to eq("As they should be, checked about 2 hours ago") }
      expect(health.at_css("time").to_h).to include("datetime" => "2026-12-17T10:00:00Z", "title" => "17 Dec 10:00 UTC")
    end

    it "shows Checking and the new run after Check now, then the new result once that run ends" do
      old = checked("fleet", "failed")
      old.update!(checked_at: 3.hours.ago)
      get instance_path(fleet, tab: "services")
      expect(head.text).to include("Check failed")
      expect(health.text).to eq("Check failed about 3 hours ago (needs attention)")
      get instance_path(fleet, tab: "services")

      post check_services_instance_path(fleet)
      run = Run.last
      follow_redirect!
      expect(head.text.squish).to include("Checking Started less than a minute ago")
      expect(head.text).not_to include("Check failed")
      expect(head.at_css("#services_check_run")["href"]).to eq(run_path(run))
      expect(head.at_css("strong").text).to eq("Checking")
      # The page listens for runs, so the worker's claim and finish refresh it (Run#broadcast_state).
      expect(page.css("turbo-cable-stream-source").map { Turbo::StreamsChannel.verified_stream_name(_1["signed-stream-name"]) }).to include("runs")

      run.claim!(worker: "w1")
      get instance_path(fleet, tab: "services")
      expect(head.at_css("strong").text).to eq("Checking")
      ServiceCheck.create!(tenant: "legacy/fleet", name: "fleet", run:, state: "in_sync", changed_tasks: 0, checked_at: Time.current)
      allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to).and_call_original
      run.finish!("succeeded")
      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).with(:runs)
      get instance_path(fleet, tab: "services")
      expect(head.text.squish).to include("As they should be Checked less than a minute ago")
      expect(head.at_css("#services_check_run")["href"]).to eq(run_path(run))
      expect(page.css("turbo-cable-stream-source").map { Turbo::StreamsChannel.verified_stream_name(_1["signed-stream-name"]) }).not_to include("runs")
      expect(health.text).to eq("As they should be, checked less than a minute ago")
    end

    it "says so in a service's About card too, on its own tab" do
      InstanceService.find_by!(name: "fleet").update!(services: { "docker" => {}, "plausible" => { "hostname" => "stats.example.net" } })
      checked("fleet", "failed")
      post check_services_instance_path(fleet)
      run = Run.last
      about = -> { get(instance_path(fleet, tab: "plausible")).then { page.at_css("section[aria-labelledby=about_heading]") } }
      expect(about.call.at_css("#about_check_run").ancestors("dd").first.text.squish).to eq("Checkingstarted less than a minute ago")
      expect(about.call.text).not_to include("Check failed")
      expect(about.call.at_css("#about_check_run")["href"]).to eq(run_path(run))
      ServiceCheck.create!(tenant: "legacy/fleet", name: "fleet", run:, state: "in_sync", changed_tasks: 0, checked_at: Time.current)
      run.update!(state: "succeeded", finished_at: Time.current)
      expect(about.call.text).to include("As they should be")
      expect(about.call.at_css("#about_check_run")["href"]).to eq(run_path(run))
    end

    it "says a check is on its way in place of what the last one found, but not of the fleet agent, and the last result on Instances" do
      checked("fleet", "failed")
      fleet.update!(fleet_host_id: 7, fleet_liveness: "stale", fleet_read_at: Time.current)
      InstanceService.for(fleet).update!(services: { "docker" => {}, ServiceCatalog::FLEET_AGENT => {} })
      Runs.check_services!(tenant: "legacy/fleet", name: "fleet", actor: operator)
      expect(health.text).to eq("Checking now")
      expect(page.at_css("#health_agent .ht small").text).to eq("Stale in Fleet Security (needs attention)")
      get instances_path
      expect(page.text).to include("Services couldn't be checked")
    end
  end

  describe "Backups (P5-POLICIES)" do
    let(:postgres) { { "app_user" => "cmdb", "app_databases" => %w[cmdb_production cmdb_production_queue], "app_password" => { "secret" => "CMDB_DB" } } }

    before do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      ServiceSecret.put!(name: "CMDB_DB", value: "the database password", actor: operator)
    end

    def bucket! = Integration.transaction { Integration.for("backup_bucket").change!(settings: { bucket: "op-works-backups" }, secret: BackupBundle.credential, actor: operator) }

    it "shows the policy main has, says when the bucket isn't set up, and opens a services change" do
      record("fleet", services: { "docker" => {}, "postgres" => postgres })
      get instance_path(fleet, tab: "postgres")
      card = page.at_css("section[aria-labelledby=backups_heading]")
      expect(card.text).to include("No backups set up", "Set up the Backup bucket first")
      # Edit settings opens its dialog on the PostgreSQL tab (SERVICE-TABS-POSTGRES).
      get card.at_css("#pg_backup_settings")["href"]
      dialog = page.at_css("dialog#pg_dialog form[action$='/change_backups']")
      expect(dialog.at_css("#backup_policy_backup_method_none")["checked"]).to eq("checked")
      expect(dialog.at_css("#backup_policy_databases")["value"]).to eq("cmdb_production")

      bucket!
      post change_backups_instance_path(fleet), params: { backup_policy: { backup_method: "pg_dump", databases: "cmdb_production", interval: "weekly", at: "01:45" } }
      change = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(change))
      expect(change.title).to eq("Backups on fleet in fleet (Legacy): pg_dump weekly at 01:45 UTC")

      get instance_path(fleet, tab: "postgres")
      expect(page.at_css("section[aria-labelledby=backups_heading]").text).to include("Change ##{change.id} for fleet's services is still open.")
    end

    it "shows the latest check and restore test, and starts either on demand once the integrations are set up (P5-RUNS)" do
      record("fleet", services: { "docker" => {}, "postgres" => postgres, "backup_agent" => { "method" => "pg_dump", "databases" => %w[cmdb_production], "interval" => "daily", "at" => "02:00", "restore_tables" => %w[jobs] } })
      get instance_path(fleet, tab: "postgres")
      card = page.at_css("section[aria-labelledby=backups_heading]")
      expect(card.text.squish).to include("Not checked yet", "Restore test None yet: one runs weekly")
      get instance_path(fleet, tab: "postgres", dialog: "backup_settings")
      expect(page.at_css("main dialog #backup_policy_restore_tables")["value"]).to eq("jobs")

      post check_backups_instance_path(fleet)
      expect(flash[:alert]).to eq("Set up Instance access and the Backup bucket in Settings, Integrations first.")
      vm_access!
      bucket!
      expect { post check_backups_instance_path(fleet) }.to change(Run, :count).by(1)
      expect { post check_backups_instance_path(fleet) }.not_to change(Run, :count)
      expect { post test_restore_instance_path(fleet) }.to change(Run, :count).by(1)
      get instance_path(fleet, tab: "postgres")
      expect(page.css("#backups button[disabled]").map(&:text)).to include("Checking…", "Testing…")
      post test_restore_instance_path(sandbox)
      expect(flash[:alert]).to eq("sandbox has no backups set up.")

      status_run, restore_run = Run.order(:id).last(2)
      BackupCheck.create!(tenant: "legacy/fleet", name: "fleet", kind: "status", state: "problem", summary: "1 problem (pg_dump).", problems: [ "op-works-backup.timer isn't running." ],
                          details: { "restore_from" => "2026-11-01T02:00:00Z" }, checked_at: Time.current, run: status_run)
      BackupCheck.create!(tenant: "legacy/fleet", name: "fleet", kind: "restore_test", state: "ok", summary: "Restored 1 database (pg_dump).", checked_at: Time.current, run: restore_run)
      get instance_path(fleet, tab: "postgres")
      card = page.at_css("section[aria-labelledby=backups_heading]")
      expect(card.text.squish).to include("1 problem (pg_dump).", "op-works-backup.timer isn't running.", "Restore test Passed")
      get instance_path(fleet, tab: "postgres", dialog: "restore_test")
      expect(page.at_css("dialog#pg_dialog").text.squish).to include("Test restore passed", "Restored the newest backup into a scratch server on fleet")
    end

    it "offers a restore into a new database, with a time for pgBackRest, and starts it or says why not (P5-RUNS)" do
      record("fleet", services: { "docker" => {}, "postgres" => postgres, "backup_agent" => { "method" => "pgbackrest", "databases" => %w[cmdb_production], "at" => "02:00" } })
      get instance_path(fleet, tab: "postgres")
      expect(page.at_css("#pg_backups_unready").text).to eq("Set up Instance access and the Backup bucket first")
      expect(page.css("section[aria-labelledby=backups_heading] form, #pg_restore")).to be_empty # nothing that would be refused
      get instance_path(fleet, tab: "postgres", dialog: "restore")
      form = page.at_css("dialog#pg_dialog form[action$='/restore']")
      expect(form.css("#restore_database option").map(&:text)).to eq(%w[cmdb_production])
      expect([ form.at_css("#restore_into")["placeholder"], form.at_css("#restore_time")["placeholder"] ]).to eq([ "cmdb_production_restored", "YYYY-MM-DD HH:MM:SS" ])

      post restore_instance_path(fleet), params: { restore: { database: "cmdb_production", into: "cmdb_copy" } }
      expect(flash[:alert]).to eq("Set up Instance access and the Backup bucket in Settings, Integrations first.")
      vm_access!
      bucket!
      BackupCheck.create!(tenant: "legacy/fleet", name: "fleet", kind: "status", state: "ok", summary: "Backups are current.", details: { "oldest_ended" => "2026-11-01T02:40:00Z" }, checked_at: Time.current)
      post restore_instance_path(fleet), params: { restore: { database: "cmdb_production", into: "cmdb_copy", time: "2026-12-01 10:00:00", zone: "UTC" } }
      run = Run.last
      expect(response).to redirect_to(run_path(run))
      expect(run.parameters).to eq("tenant" => "legacy/fleet", "instance" => "fleet", "database" => "cmdb_production", "into" => "cmdb_copy", "time" => "2026-12-01 10:00:00")
      post restore_instance_path(fleet), params: { restore: { database: "cmdb_production", into: "cmdb_production" } }
      expect(flash[:alert]).to eq("Nothing was restored: into must differ from the database restored.")
      post restore_instance_path(fleet), params: { restore: "x" }
      expect(flash[:alert]).to eq("Nothing was restored: no database isn't one the policy backs up.")
      post restore_instance_path(fleet), params: { restore: { database: "postgres" } }
      expect(flash[:alert]).to eq("Nothing was restored: postgres isn't one the policy backs up.")
      post restore_instance_path(fleet), params: { restore: { database: "cmdb_production" } }
      expect(Run.last.parameters).not_to have_key("into")
      post restore_instance_path(sandbox), params: { restore: { database: "cmdb_production" } }
      expect(flash[:alert]).to eq("sandbox has no backups set up.")
    end

    it "shows a policy that is applied, and why nothing was opened" do
      record("fleet", services: { "docker" => {}, "postgres" => postgres, "backup_agent" => { "method" => "pgbackrest", "databases" => %w[cmdb_production], "at" => "03:00" } })
      get instance_path(fleet, tab: "postgres")
      expect(page.at_css("section[aria-labelledby=backups_heading]").text.squish).to include("pgBackRestFull on Sundays, differential other days, WAL continuously", "Daily at 03:00 UTC, full on Sundays, kept about 4 weeks", "cmdb_production")

      bucket!
      post change_backups_instance_path(fleet), params: { backup_policy: { backup_method: "pg_dump", databases: "cmdb_production, cmdb_other", interval: "daily", at: "9am" } }
      expect(response).to have_http_status(:unprocessable_content)
      card = page.at_css("dialog#pg_dialog")
      expect(card.at_css("[role=alert]").text).to include("At isn't valid")
      expect([ card.at_css("#backup_policy_backup_method_pg_dump")["checked"], card.at_css("#backup_policy_databases")["value"] ]).to eq([ "checked", "cmdb_production, cmdb_other" ]) # as typed
      post change_backups_instance_path(fleet), params: { backup_policy: "x" }
      expect(response).to have_http_status(:unprocessable_content)

      # Without PostgreSQL there is no PostgreSQL tab, so no Backups card: its address shows the Services tab.
      record("sandbox", services: { "docker" => {} })
      get instance_path(sandbox, tab: "postgres")
      expect(page.at_css("section[aria-labelledby=backups_heading]")).to be_nil
      expect(page.at_css("#services_heading")).to be_present
    end
  end

  describe "a services change" do
    let(:catalog_record) { StoredCatalog.record!(catalog:, commit_sha: "c" * 40) }

    it "shows a services change's check and approval in Ansible's words, without a power-off box (R152-6)" do
      catalog_record
      ServiceSecret.put!(name: "CMDB_DB", value: "the database password", actor: operator)
      change = ChangeRequest.propose!(root: "legacy/fleet", title: "Services on fleet", kind: "services", actor: operator,
                                      files: [ { "services" => { "name" => "fleet", "services" => { "docker" => {} } } } ])
      run = Run.create!(job_type: "service_propose", parameters: { "tenant" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded",
                        summary: "Ansible's check: 2 tasks would change.", **Run.starter_columns(operator))
      change.update!(state: "waiting_for_approval", plan_run: run, plan_hash: "f" * 64, head_sha: "b" * 40, base_sha: "a" * 40, pr_number: 7)
      get change_request_path(change)
      expect(response).to have_http_status(:ok)
      expect(page.text).to include("Ansible's check: 2 tasks would change.", "Ansible's check, which changes nothing.", "bbbbbbb, the pull request's head",
                                   "Change services on fleet", "instance_fleet.services.yml")
      expect(page.at_css("input[name=power_off]")).to be_nil
    end
  end

  describe "Settings → Service secrets" do
    let!(:totp_secret) { enrol_second_factor(operator).first }

    def save(name, value, code: totp_code(totp_secret)) = post service_secrets_path, params: { service_secret: { name:, value: }, second_factor_code: code }

    it "lists the names services need, who set each, and never a value" do
      record("fleet", services: { "postgres" => { "app_user" => "cmdb", "app_databases" => [ "cmdb_production" ], "app_password" => { "secret" => "CMDB_DB" } } })
      ServiceSecret.put!(name: "UNUSED_SECRET", value: "a value that stays hidden", actor: operator)
      get service_secrets_path
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(page.at_css("#secret_CMDB_DB").text.squish).to eq("CMDB_DB Used by fleet Not set Runs of fleet are refused")
      expect(page.at_css("#secret_UNUSED_SECRET").text.squish).to match(/\AUNUSED_SECRET Used by No instance's services Set .+ UTC, by #{Regexp.escape(operator.email)} Remove\z/)
      expect(response.body).not_to include("a value that stays hidden")
    end

    it "saves with a second factor, sealed at once, and refuses a bad name or value without saving" do
      save("CMDB_DB", "the database password", code: "000000")
      expect(response).to have_http_status(:forbidden)
      expect(ServiceSecret.count).to eq(0)

      save("CMDB_DB", "the database password")
      expect(response).to redirect_to(service_secrets_path)
      expect(flash[:notice]).to eq("Saved CMDB_DB.")
      expect(ServiceSecret.sole.value).to eq("the database password")

      save("lower", "a long enough value")
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.text).to include("Name must be an environment variable name")
      expect(page.at_css("#service_secret_name")["value"]).to eq("lower")
      save("OTHER", "")
      expect(page.text).to include("Value must be one line of text, 8 characters")
      expect(ServiceSecret.count).to eq(1)
    end

    it "refuses a form that isn't one, saving nothing" do
      post service_secrets_path, params: { service_secret: "x" }
      expect(response).to have_http_status(:forbidden)
      post service_secrets_path, params: { service_secret: "x", second_factor_code: totp_code(totp_secret) }
      expect(response).to have_http_status(:unprocessable_content)
      expect(ServiceSecret.count).to eq(0)
    end

    it "asks for the value again on the page without a script, and never shows it" do
      get service_secrets_path
      expect(page.at_css('meta[name="turbo-cache-control"]')["content"]).to eq("no-cache")
      expect_second_factor_form(page.at_css("form[data-second-factor]"), "save the secret CMDB_DB", fill: { "service_secret[name]" => "CMDB_DB" }, secrets: { "service_secret[value]" => "the database password" })
      expect(captured_log { save("CMDB_DB", "the database password", code: nil) }).not_to include("the database password")
      expect(ServiceSecret.count).to eq(0)
    end

    it "asks before removing one, saying what it stops (owner, 2026-12-22), then removes it with a second factor" do
      record("fleet", services: { "postgres" => { "app_user" => "cmdb", "app_databases" => [ "cmdb_production" ], "app_password" => { "secret" => "CMDB_DB" } } })
      ServiceSecret.put!(name: "UNUSED_SECRET", value: "another long value", actor: operator)
      ServiceSecret.put!(name: "CMDB_DB", value: "the database password", actor: operator)
      get service_secrets_path
      expect(page.at_css("main dialog")).to be_nil
      get page.at_css("#remove_secret_CMDB_DB")["href"]
      expect(page.at_css("#remove_secret_dialog h2").text).to eq("Remove CMDB_DB?")
      expect(page.at_css("#remove_secret_dialog p").text).to eq("fleet uses it. Changes to its services are refused until it is set again.")
      expect_second_factor_form(page.at_css("#remove_secret_dialog form"), "remove the secret CMDB_DB")
      get service_secrets_path(remove: "UNUSED_SECRET")
      expect(page.at_css("#remove_secret_dialog p").text).to eq("No instance's services use it.")
      get service_secrets_path(remove: "NOT_ONE")
      expect(page.at_css("#remove_secret_dialog")).to be_nil
      ServiceSecret.find_by!(name: "UNUSED_SECRET").remove!(actor: operator)
      delete service_secret_path("CMDB_DB"), params: { second_factor_code: totp_code(totp_secret) }
      expect(response).to redirect_to(service_secrets_path)
      expect(ServiceSecret.count).to eq(0)
    end
  end
end

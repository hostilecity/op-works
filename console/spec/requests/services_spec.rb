require "rails_helper"

# Services (P4-INSTALL, FR-4.2, AC-4.2, AC-4.3; mockup services.html): the catalog, what is installed where and drift,
# an instance's services with Check now, and Settings → Service secrets.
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

  describe "the Services page" do
    it "says nothing is recorded before the first plan" do
      get services_path
      expect(page.text).to include("Nothing recorded yet", "records them from main")
    end

    it "lists the catalog as main had it, where each service is installed, and each instance's latest check" do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      record("fleet", services: { "docker" => {}, "postgres" => { "app_user" => "cmdb", "app_databases" => [ "cmdb_production" ], "app_password" => { "secret" => "CMDB_DB" } } })
      record("sandbox", services: { "docker" => {} })
      record("ghost", services: { "docker" => {} }) # not a current instance
      checked("fleet", "drifted", 2)
      checked("sandbox", "in_sync", 0)
      get services_path
      expect(page.text).to include("as main had it at ccccccc", "PostgreSQL", "1 instance, 1 drifted", "2 instances, 1 drifted", "Drifted: 2 tasks would change", "In sync")
      expect(page.text).not_to include("ghost")
      expect(page.at_css("a[href='#{instance_path(fleet)}']")).to be_present
      expect(page.text).to include("Installed by cloud-init on first boot") if catalog.entries.values.any? { !_1.ansible? }

      # Its own Tenant select (PROJECT-PAGES): where each is installed, in that tenant only; an unknown one is ignored.
      get services_path(tenant: "legacy/homealert")
      expect(page.at_css("select#services_tenant option[selected]")["value"]).to eq("legacy/homealert")
      expect(page.at_css("a[href='#{instance_path(fleet)}']")).to be_nil
      get services_path(tenant: "nope")
      expect(response).to redirect_to(services_path)
      expect(flash[:alert]).to eq("There is no tenant nope.")
    end

    it "says so when the recorded catalog no longer checks" do
      StoredCatalog.create!(commit_sha: "c" * 40, entries: { "docker" => "name: docker\n" }, synced_at: Time.current)
      get services_path
      expect(page.text).to include("The catalog on main doesn't check, so it isn't shown: docker:")
    end
  end

  describe "an instance's services" do
    it "shows what main has, the latest check, and secret inputs by name only" do
      record("fleet", services: { "docker" => {}, "postgres" => { "app_user" => "cmdb", "app_databases" => [ "cmdb_production", "cmdb_cache" ], "app_password" => { "secret" => "CMDB_DB" } } })
      check = checked("fleet", "failed")
      get instance_path(fleet, tab: "services")
      card = page.at_css("section[aria-labelledby=services_heading]").text
      expect(card).to include("Check failed", "checked less than a minute ago", "postgres", "cmdb_production, cmdb_cache", "secret CMDB_DB", "Checks need VM access")
      expect(page.at_css("a[href='#{run_path(check.run)}']")).to be_present
    end

    it "says when nothing is recorded, when the file isn't the console's, and when there are no services or checks" do
      get instance_path(fleet, tab: "services")
      expect(page.text).to include("Not recorded yet: the next plan of fleet (Legacy) records what main says.")
      record("fleet", state: "edited", problem: "not a file the console generated, or edited since")
      get instance_path(fleet, tab: "services")
      expect(page.text).to include("Its services file isn't the console's", "instance_fleet.services.yml: not a file the console generated")
      record("sandbox", state: "none")
      get instance_path(sandbox, tab: "services")
      expect(page.text).to include("No services on main.")
      InstanceService.find_by(name: "sandbox").update!(state: "generated", services: { "docker" => {} })
      vm_access!
      get instance_path(sandbox, tab: "services")
      expect(page.text).to include("Not checked yet", "None")
      expect(page.text).not_to include("Checks need VM access")
    end

    it "starts a check with Check now, once, and only with VM access set up and services to check" do
      post check_services_instance_path(fleet)
      expect(flash[:alert]).to eq("Set up VM access in Settings, Integrations first.")
      vm_access!
      post check_services_instance_path(fleet)
      expect(flash[:alert]).to eq("fleet has no services on main to check.")
      record("fleet", services: { "docker" => {} })
      expect { post check_services_instance_path(fleet) }.to change(Run, :count).by(1)
      expect(flash[:notice]).to eq("Checking fleet's services.")
      expect(Run.last.parameters).to eq("tenant" => "legacy/fleet", "instance" => "fleet")
      expect { post check_services_instance_path(fleet) }.not_to change(Run, :count)
      expect(flash[:notice]).to eq("A check of fleet's services is already on its way.")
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
      get instance_path(fleet, tab: "backups")
      card = page.at_css("section[aria-labelledby=backups_heading]")
      expect(card.text).to include("No backup policy on main", "Backups need the Backup bucket")
      expect(card.at_css("#backup_policy_backup_method_none")["checked"]).to eq("checked")
      expect(card.at_css("#backup_policy_databases")["value"]).to eq("cmdb_production")

      bucket!
      post change_backups_instance_path(fleet), params: { backup_policy: { backup_method: "pg_dump", databases: "cmdb_production", interval: "weekly", at: "01:45" } }
      change = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(change))
      expect(change.title).to eq("Backups on fleet in fleet (Legacy): pg_dump weekly at 01:45 UTC")

      get instance_path(fleet, tab: "backups")
      expect(page.at_css("section[aria-labelledby=backups_heading]").text).to include("Change ##{change.id} for fleet's services is still open.")
    end

    it "shows the latest check and restore test, and starts either on demand once the integrations are set up (P5-RUNS)" do
      record("fleet", services: { "docker" => {}, "postgres" => postgres, "backup_agent" => { "method" => "pg_dump", "databases" => %w[cmdb_production], "interval" => "daily", "at" => "02:00", "restore_tables" => %w[jobs] } })
      get instance_path(fleet, tab: "backups")
      card = page.at_css("section[aria-labelledby=backups_heading]")
      expect(card.text).to include("Not checked yet", "Restore test: no restore test yet")
      expect(card.at_css("#backup_policy_restore_tables")["value"]).to eq("jobs")

      post check_backups_instance_path(fleet)
      expect(flash[:alert]).to eq("Set up VM access and the Backup bucket in Settings, Integrations first.")
      vm_access!
      bucket!
      expect { post check_backups_instance_path(fleet) }.to change(Run, :count).by(1)
      expect(flash[:notice]).to eq("Checking fleet's backups.")
      post check_backups_instance_path(fleet)
      expect(flash[:notice]).to eq("A check of fleet's backups is already on its way.")
      expect { post test_restore_instance_path(fleet) }.to change(Run, :count).by(1)
      expect(flash[:notice]).to eq("Testing a restore of fleet's newest backup.")
      post test_restore_instance_path(sandbox)
      expect(flash[:alert]).to eq("sandbox has no backup policy on main.")

      status_run, restore_run = Run.order(:id).last(2)
      BackupCheck.create!(tenant: "legacy/fleet", name: "fleet", kind: "status", state: "problem", summary: "1 problem (pg_dump).", problems: [ "op-works-backup.timer isn't running." ],
                          details: { "restore_from" => "2026-11-01T02:00:00Z" }, checked_at: Time.current, run: status_run)
      BackupCheck.create!(tenant: "legacy/fleet", name: "fleet", kind: "restore_test", state: "ok", summary: "Restored 1 database (pg_dump).", checked_at: Time.current, run: restore_run)
      get instance_path(fleet, tab: "backups")
      card = page.at_css("section[aria-labelledby=backups_heading]")
      expect(card.text).to include("1 problem (pg_dump).", "op-works-backup.timer isn't running.", "Can restore to any moment since", "Restore test: Restored 1 database")
    end

    it "offers a restore into a new database, with a time for pgBackRest, and starts it or says why not (P5-RUNS)" do
      record("fleet", services: { "docker" => {}, "postgres" => postgres, "backup_agent" => { "method" => "pgbackrest", "databases" => %w[cmdb_production], "at" => "02:00" } })
      get instance_path(fleet, tab: "backups")
      form = page.at_css("section[aria-labelledby=backups_heading] form[action$='/restore']")
      expect(form.css("#restore_database option").map(&:text)).to eq(%w[cmdb_production])
      expect([ form.at_css("#restore_into")["placeholder"], form.at_css("#restore_time")["placeholder"] ]).to eq([ "<database>_restored", "YYYY-MM-DD HH:MM:SS" ])

      post restore_instance_path(fleet), params: { restore: { database: "cmdb_production", into: "cmdb_copy" } }
      expect(flash[:alert]).to eq("Set up VM access and the Backup bucket in Settings, Integrations first.")
      vm_access!
      bucket!
      post restore_instance_path(fleet), params: { restore: { database: "cmdb_production", into: "cmdb_copy", time: "2026-12-01 10:00:00" } }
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
      expect(flash[:alert]).to eq("sandbox has no backup policy on main.")
    end

    it "shows a policy that is applied, and why nothing was opened" do
      record("fleet", services: { "docker" => {}, "postgres" => postgres, "backup_agent" => { "method" => "pgbackrest", "databases" => %w[cmdb_production], "at" => "03:00" } })
      get instance_path(fleet, tab: "backups")
      expect(page.at_css("section[aria-labelledby=backups_heading]").text).to include("pgBackRest: full on Sundays, differential other days, at 03:00 UTC", "cmdb_production")

      bucket!
      post change_backups_instance_path(fleet), params: { backup_policy: { backup_method: "pg_dump", databases: "cmdb_production, cmdb_other", interval: "daily", at: "9am" } }
      expect(response).to have_http_status(:unprocessable_content)
      card = page.at_css("section[aria-labelledby=backups_heading]")
      expect(card.at_css("[role=alert]").text).to include("At isn't valid")
      expect([ card.at_css("#backup_policy_backup_method_pg_dump")["checked"], card.at_css("#backup_policy_databases")["value"] ]).to eq([ "checked", "cmdb_production, cmdb_other" ]) # as typed
      post change_backups_instance_path(fleet), params: { backup_policy: "x" }
      expect(response).to have_http_status(:unprocessable_content)

      record("sandbox", services: { "docker" => {} })
      get instance_path(sandbox, tab: "backups")
      expect(page.at_css("section[aria-labelledby=backups_heading]").text).to include("Backups need the PostgreSQL service on sandbox")
    end
  end

  describe "Change services" do
    let(:catalog_record) { StoredCatalog.record!(catalog:, commit_sha: "c" * 40) }

    it "offers the catalog's services with their inputs, and opens a change" do
      catalog_record
      ServiceSecret.put!(name: "CMDB_DB", value: "the database password", actor: operator)
      record("fleet", services: { "docker" => {} })
      get instance_path(fleet, tab: "services")
      card = page.at_css("section[aria-labelledby=change_services_heading]")
      expect(card.at_css("#services_request_selected_docker")["checked"]).to eq("checked")
      expect(card.at_css("#services_request_inputs_postgres_app_password")).to be_present
      expect(card.text).to include("Unticking it stops the console managing it")
      method = card.at_css("select#services_request_inputs_backup_agent_method")
      expect(method.css("option").map { _1["value"] }).to eq([ "", "pg_dump", "pgbackrest" ]) # nothing chosen yet
      expect(card.at_css("input#services_request_inputs_backup_agent_keep_full")["type"]).to eq("number")
      expect(card.at_css("input#services_request_inputs_backup_agent_at")["placeholder"]).to eq("HH:MM")
      expect(card.at_css("#services_request_inputs_backup_agent_at_hint").text).to start_with("UTC, as HH:MM.")

      post change_services_instance_path(fleet), params: { services_request: { selected: { docker: "1", postgres: "1" },
                                                                                inputs: { postgres: { app_user: "cmdb", app_databases: "cmdb_production", app_password: "CMDB_DB" } } } }
      change = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(kind: "services", target_path: "tf-config/projects/fleet/instance_fleet.services.yml")

      get instance_path(fleet, tab: "services")
      expect(page.text).to include("Change ##{change.id} for fleet's services is still open.")
    end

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
      expect(page.text).to include("Ansible's check: 2 tasks would change.", "Ansible's check, which changes nothing, of commit bbbbbbb",
                                   "only if main's services file and Ansible roles are the ones checked here", "instance_fleet.services.yml")
      expect(page.at_css("input[name=power_off]")).to be_nil
    end

    it "shows why nothing was opened, refuses before a catalog is recorded, and takes malformed fields as nothing (R152-4)" do
      get instance_path(fleet, tab: "services")
      expect(page.text).to include("Services can be changed once a plan has recorded the catalog from main")
      catalog_record
      post change_services_instance_path(fleet), params: { services_request: { selected: { postgres: "1" } } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.text).to include("Nothing was opened.", "Postgres.app_user is required")
      post change_services_instance_path(fleet)
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.text).to include("Nothing was opened.")
      post change_services_instance_path(fleet), params: { services_request: { selected: "docker", inputs: { docker: "x" } } }
      expect(response).to have_http_status(:unprocessable_content)
      post change_services_instance_path(fleet), params: { services_request: { selected: { docker: "1" }, inputs: { docker: "x" } } }
      expect(response).to redirect_to(change_request_path(ChangeRequest.last))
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
      expect(page.text).to include("CMDB_DB", "fleet", "Not set: runs of fleet are refused", "UNUSED_SECRET", "No instance's services", "by #{operator.email}")
      expect(response.body).not_to include("a value that stays hidden")
    end

    it "saves with a second factor, sealed at once, and refuses a bad name or value without saving" do
      save("CMDB_DB", "the database password", code: "000000")
      expect(response).to have_http_status(:forbidden)
      expect(ServiceSecret.count).to eq(0)

      save("CMDB_DB", "the database password")
      expect(response).to redirect_to(service_secrets_path)
      expect(flash[:notice]).to eq("Saved CMDB_DB. It reaches Ansible on the worker only.")
      expect(ServiceSecret.sole.value).to eq("the database password")

      save("lower", "a long enough value")
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.text).to include("Name must be an environment variable name")
      expect(page.at_css("#service_secret_name")["value"]).to eq("lower")
      save("OTHER", "")
      expect(page.text).to include("Value must be one line of text, 8 characters")
      expect(ServiceSecret.count).to eq(1)
    end

    it "removes one with a second factor" do
      ServiceSecret.put!(name: "CMDB_DB", value: "the database password", actor: operator)
      delete service_secret_path("CMDB_DB"), params: { second_factor_code: totp_code(totp_secret) }
      expect(response).to redirect_to(service_secrets_path)
      expect(ServiceSecret.count).to eq(0)
    end
  end
end

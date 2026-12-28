require "rails_helper"

# The PostgreSQL tab (SERVICE-TABS-POSTGRES, FR-4.2, FR-5.1, FR-5.4, FR-5.5; mockups services-v3-postgres*.html), on a
# tenant's own root: the read with its time and Refresh, the tiles, backups with their actions, hygiene with
# maintenance, databases and their size chart, the largest tables, recent runs, and each dialog. Every action is a
# worker run; none prints a value of a statement.
RSpec.describe "PostgreSQL tab", :signed_in, type: :request do
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:now) { Time.utc(2026, 12, 16, 14, 2) }
  let!(:tenant) { new_tenant!("shadetree", posture: "protected", vlan_id: 2702, subnet: "10.27.192.16/28", state: "ready", interface_identifier: "opt8", root_written: true) }
  let!(:vm) { Instance.create!(tenant: "shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true, power_state: "on", family: "debian13",
                               num_cpus: 4, memory_mb: 8192, disk_gb: 120, ipv4: "10.27.192.20", dns_name: "shadetree-vm.hostilecity.net") }
  let(:postgres) { { "app_user" => "shadetree", "app_databases" => %w[shadetree_production shadetree_production_queue], "app_password" => { "secret" => "SHADETREE_DB" } } }
  let(:pgbackrest) { { "method" => "pgbackrest", "databases" => %w[shadetree_production], "at" => "02:00", "keep_full" => 4, "restore_tables" => %w[jobs invoices users] } }
  let(:secret) { "hunter2-literal-secret" }
  let(:data) do
    { "server" => { "version" => "17.6 (Debian 17.6-1.pgdg13+1)", "version_num" => 170_006, "started_at" => (now - 9.days - 4.hours).to_i, "connections" => 23,
                    "max_connections" => 100, "data_checksums" => "off", "password_encryption" => "scram-sha-256" },
      "databases" => [ { "name" => "shadetree_production", "bytes" => 18_400_000_000 }, { "name" => "shadetree_production_cable", "bytes" => 90_000_000 },
                       { "name" => "shadetree_production_cache", "bytes" => 1_200_000_000 }, { "name" => "shadetree_production_queue", "bytes" => 1_700_000_000 } ],
      "tables" => { "shadetree_production" => { "count" => 61, "stats_reset" => (now - 41.days).to_i }, "shadetree_production_queue" => { "count" => 9, "stats_reset" => nil } },
      "errors" => {},
      "largest" => [
        t("shadetree_production", "jobs", 1_240_000, 6_100_000_000, 1_216_000, 24_000, now - 3.hours, now - 3.hours),
        t("shadetree_production", "invoices", 642_000, 3_400_000_000, 616_000, 26_000, now - 15.hours, now - 15.hours),
        t("shadetree_production", "line_items", 3_900_000, 2_200_000_000, 3_860_000, 39_000, now - 8.hours, now - 8.hours),
        t("shadetree_production_queue", "solid_queue_jobs", 2_100_000, 1_600_000_000, 1_449_000, 651_000, now - 6.days, now - 6.days),
        t("shadetree_production", "users", 48_000, 210_000_000, 47_800, 200, now - 3.days, now - 3.days),
        t("shadetree_production", "active_storage_blobs", 210_000, 96_000_000, 208_000, 2_000, now - 9.days, now - 2.days)
      ],
      "dead" => [ { "database" => "shadetree_production_queue", "schema" => "public", "table" => "solid_queue_jobs", "live" => 1_449_000, "dead" => 651_000,
                    "autovacuum" => (now - 6.days).to_i, "bytes" => 1_600_000_000 } ],
      "bloat" => [ { "database" => "shadetree_production", "schema" => "public", "index" => "index_jobs_on_status", "table" => "jobs", "bytes" => 1_080_000_000,
                     "bloat_bytes" => 410_000_000, "bloat_pct" => 38.0 } ],
      "unused" => [ { "database" => "shadetree_production", "schema" => "public", "index" => "index_invoices_on_legacy_number", "table" => "invoices", "bytes" => 280_000_000,
                      "since" => (now - 41.days).to_i } ],
      "sessions" => [ { "pid" => 48_211, "database" => "shadetree_production_queue", "application" => "shadetree-job", "state" => "idle in transaction", "seconds" => 840,
                        "statement" => "UPDATE solid_queue_jobs SET finished_at = $1 WHERE id = $2", "started" => (now - 1.hour).to_i } ],
      "latest_version" => "17.7" }
  end

  def t(db, table, rows, bytes, live, dead, vacuum, analyze)
    { "database" => db, "schema" => "public", "table" => table, "rows" => rows, "bytes" => bytes, "live" => live, "dead" => dead, "autovacuum" => vacuum.to_i, "autoanalyze" => analyze.to_i }
  end

  def page = Nokogiri::HTML(response.body)

  def dialog = page.at_css("dialog#pg_dialog")

  # A node's text with a space between its elements' texts, as a reader hears it.
  def words(node) = node.xpath(".//text()").map(&:text).join(" ").squish

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def run!(job_type, state, parameters = {}, summary: nil, by: Audit::SYSTEM, at: now)
    Run.create!(job_type:, parameters: { "tenant" => "shadetree", "instance" => "shadetree" }.merge(parameters), root: "shadetree", state:, summary:, created_at: at,
                started_at: (at if state != "queued"), finished_at: (at + 4.minutes if Run::FINISHED.include?(state)), failure_reason: ("exit_status" if state == "failed"), **Run.starter_columns(by))
  end

  def services!(backup_agent = pgbackrest)
    InstanceService.create!(tenant: "shadetree", name: "shadetree", state: "generated", commit_sha: "a" * 40, synced_at: now,
                            services: { "docker" => {}, "postgres" => postgres, **({ "backup_agent" => backup_agent } if backup_agent) })
  end

  def read!(more = {}) = PostgresRead.create!(tenant: "shadetree", name: "shadetree", run: run!("postgres_read", "succeeded", at: now - 2.minutes), read_at: now, data: data.merge(more))

  def vm_access! = Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }

  def bucket! = Integration.transaction { Integration.for("backup_bucket").change!(settings: { bucket: "hostilecity-backups" }, secret: BackupBundle.credential, actor: operator) }

  # 90 days of daily sizes: the main database growing, the others steady, and the disk.
  def sizes!
    91.times do |day|
      at = now - (90 - day).days
      [ [ "database", "shadetree_production", 16_300_000_000 + (day * 23_000_000), nil ], [ "database", "shadetree_production_queue", 1_700_000_000, nil ],
        [ "database", "shadetree_production_cache", 1_200_000_000, nil ], [ "database", "shadetree_production_cable", 90_000_000, nil ],
        [ "filesystem", "/", 68_000_000_000 + (day * 23_000_000), 120_000_000_000 ], [ "filesystem", "/boot", 100_000_000, 500_000_000 ] ].each do |kind, subject, bytes, capacity|
        SizeSample.create!(tenant: "shadetree", name: "shadetree", kind:, subject:, bytes:, capacity:, taken_at: at)
      end
    end
  end

  def backup_checks!
    BackupCheck.create!(tenant: "shadetree", name: "shadetree", kind: "status", state: "ok", backup_method: "pgbackrest", checked_at: now - 8.hours, run: run!("backup_check", "succeeded", at: now - 8.hours),
                        summary: "Backups are current (pgbackrest, newest 2026-12-16 02:06:12 UTC).", last_backup_at: Time.utc(2026, 12, 16, 2, 6, 12),
                        details: { "backups" => [ { "at" => "2026-12-13T02:41:00Z", "type" => "full", "bytes" => 17_900_000_000, "error" => false, "seconds" => 2460 },
                                                  { "at" => "2026-12-16T02:06:12Z", "type" => "diff", "bytes" => 1_800_000_000, "error" => false, "seconds" => 372 } ],
                                   "oldest_ended" => "2026-11-22T02:41:07Z", "last_archived_at" => "2026-12-16T06:09:20Z" })
    BackupCheck.create!(tenant: "shadetree", name: "shadetree", kind: "restore_test", state: "ok", backup_method: "pgbackrest", checked_at: Time.utc(2026, 12, 14, 6, 52),
                        run: run!("restore_test", "succeeded", at: Time.utc(2026, 12, 14, 6, 40)), summary: "Restored 1 database (pgbackrest).",
                        details: { "shadetree_production" => [ 61, { "jobs" => 1_238_904, "invoices" => 641_877, "users" => 48_112 } ] })
  end

  before do
    travel_to now
    StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
    ServiceSecret.put!(name: "SHADETREE_DB", value: "the database password", actor: operator)
  end

  after { travel_back }

  it "shows the read with its time, the tiles, backups, hygiene, databases against the disk, the largest tables, recent runs and About" do
    services!
    read!
    sizes!
    backup_checks!
    run!("postgres_maintenance", "succeeded", { "action" => "vacuum", "database" => "shadetree_production", "table" => "jobs" }, by: operator, at: Time.utc(2026, 12, 1, 9))
    bucket!
    vm_access!
    get instance_path(vm, tab: "postgres")
    dump("postgres-tab")
    expect(response).to have_http_status(:ok)
    expect(page.at_css("#pg_asof").text.squish).to eq("Read less than a minute ago Refresh")
    expect(page.at_css("#pg_asof a")["href"]).to eq(run_path(PostgresRead.sole.run_id))
    expect(page.at_css("#pg_asof form")["action"]).to eq(refresh_postgres_instance_path(vm))
    expect(page.css(".tab > .figs > div").map { words(_1) }).to eq([ "Version 17.6 17.7 is out · Upgrade", "Up for 9 days Since 7 Dec 10:02 UTC", "Connections 23 of 100 At the last read",
                                                         "Size 19.9 GB 4 databases · +1.93 GB in 90 days", "Data checksums Off Set when the cluster was made" ])

    backups = words(page.at_css("section#backups"))
    expect(backups).to include("Up to date. Can restore to any moment since Sun 22 Nov 02:42 UTC .", "WAL last archived about 8 hours ago.", "Last backup Differential, today 02:06 UTC 1.68 GB, took 6 min 12 s",
                               "Last full Sun 13 Dec 02:41 UTC 16.7 GB, took 41 min", "Next Tomorrow 02:00 UTC Differential", "Restore test Passed Mon 14 Dec 06:52",
                               "jobs, invoices, users counted", "Method pgBackRest", "Kept 4 full backups, about 4 weeks", "gs://hostilecity-backups/pgbackrest/shadetree",
                               "Encryption Encrypted (AES-256, pgBackRest)")
    expect(page.css("section#backups .nt i").map { _1["class"] }).to eq(([ nil ] * 13) + [ "ok" ])
    expect(page.at_css("section#backups .nt")["aria-label"]).to eq("Last 14 nights: 1 with a backup, 13 with nothing recorded")
    # Each action once, in its section; no Actions card and no Run or Confirm tags.
    expect(page.css("section#backups .bs").map(&:text)).to eq([ "Back up now", "Test restore", "Check backups now", "Edit schedule", "Restore" ])
    expect(page.css("section#hygiene .it > a").map(&:text)).to eq([ "VACUUM ANALYZE", "Reindex concurrently", "End session" ])
    expect(page.text).not_to include("Actions")
    expect(page.css("section#hygiene li strong").map { _1.text.squish }).to eq([
      "solid_queue_jobs is 31% dead rows", "index_jobs_on_status is about 38% bloat (391 MB)", "A session idle in a transaction for 14 min",
      "No long-running queries", "index_invoices_on_legacy_number: 267 MB, no scans in about 1 month", "PostgreSQL 17.7 is out"
    ])
    expect(page.at_css("section#hygiene").text).to include("UPDATE solid_queue_jobs SET finished_at = $1 WHERE id = $2 (values hidden)")

    databases = page.at_css("section[aria-labelledby=pg_databases_heading]")
    expect(databases.at_css("table.pg-table").css("tbody tr").map { _1.css("td").map { |td| td.text.squish } }).to eq([
      [ "shadetree_production", "17.1 GB", "61", "+1.93 GB", "Backed up" ], [ "shadetree_production_cable", "85.8 MB", "—", "Steady", "Backed up" ],
      [ "shadetree_production_cache", "1.12 GB", "—", "Steady", "Backed up" ], [ "shadetree_production_queue", "1.58 GB", "9", "Steady", "Backed up" ]
    ])
    expect(databases.at_css("svg[role=img]")["aria-label"]).to eq("shadetree_production went from 15.2 GB to 17.1 GB in 90 days; the 112 GB disk has 46.5 GB free")
    expect(databases.text.squish).to include("Download CSV", "The data is in /opt/postgres/data on the instance's 112 GB disk (/).", "the disk is full in almost 6 years",
                                             "an alert fires when it is due within 30 days")
    expect(page.css("section[aria-labelledby=pg_tables_heading] tbody tr").map { _1.at_css("b").text }).to eq(%w[jobs invoices line_items solid_queue_jobs users active_storage_blobs])
    expect(page.css("section[aria-labelledby=pg_tables_heading] tr.warn").map { _1.at_css("b").text }).to eq(%w[solid_queue_jobs])
    expect(page.at_css("section[aria-labelledby=pg_runs_heading]").text.squish).to include("Restore test run #", "VACUUM ANALYZE jobs run #", "by #{operator.email}")
    expect(words(page.at_css("section[aria-labelledby=about_heading]"))).to include("Image op-works/postgres-pgbackrest:17", "Password auth scram-sha-256, set by the postgres role",
                                                                                         "Data files aren't encrypted by PostgreSQL")
    # The Services tab no longer charts sizes when PostgreSQL's tab does.
    get instance_path(vm, tab: "services")
    expect(page.at_css("#sizes_heading")).to be_nil
  end

  it "says when it hasn't been read, is reading, or is stale, and shows a pg_dump policy, no policy, and sizes without a read" do
    services!("method" => "pg_dump", "databases" => %w[shadetree_production], "interval" => "weekly", "at" => "03:00")
    run!("postgres_read", "running")
    get instance_path(vm, tab: "postgres")
    expect(page.at_css("#pg_asof").text.squish).to eq("Not read yet Reading…")
    Run.where(job_type: "postgres_read").update_all(state: "succeeded")
    get instance_path(vm, tab: "postgres")
    expect(page.at_css("#pg_asof").text.squish).to eq("Not read yet Set up Instance access first")
    run!("postgres_read", "running")
    vm_access!
    bucket!
    get instance_path(vm, tab: "postgres")
    expect(page.at_css("#pg_asof").text.squish).to eq("Not read yet Reading…")
    expect(page.at_css(".tab > .figs")).to be_nil
    expect(page.at_css("section[aria-labelledby=pg_databases_heading]").text.squish).to include("No databases read yet.", "Sizes aren't measured yet")
    expect(words(page.at_css("section#backups"))).to include("Not checked yet.", "Last backup None yet", "Next Sun 20 Dec 03:00 UTC pg_dump", "Restore test None yet",
                                                                  "Kept By the bucket's lifecycle rules", "gs://hostilecity-backups/pgdump/weekly/shadetree/", "Encrypted (age)")

    BackupCheck.create!(tenant: "shadetree", name: "shadetree", kind: "status", state: "problem", backup_method: "pg_dump", checked_at: now, summary: "1 problem (pg_dump). op-works-backup.timer isn't running.",
                        problems: [ "op-works-backup.timer isn't running." ], details: { "shadetree_production" => { "name" => "x", "bytes" => 612_000_000, "at" => "2026-12-13T03:00:05Z" } })
    BackupCheck.create!(tenant: "shadetree", name: "shadetree", kind: "restore_test", state: "failed", checked_at: now,
                        summary: "Not enough free disk for a restore test: 14 GB free, and a copy of 18 GB needs that plus 10% and 5 GB.")
    SizeSample.create!(tenant: "shadetree", name: "shadetree", kind: "database", subject: "shadetree_production", bytes: 5, taken_at: now)
    read!("latest_version" => nil, "largest" => [], "errors" => { "shadetree_production_queue" => "too many connections" }).update!(read_at: now - 3.hours)
    get instance_path(vm, tab: "postgres")
    expect(page.at_css("#pg_asof").text.squish).to include("Older than two hours")
    expect(words(page.at_css(".tab > .figs > div"))).to eq("Version 17.6 Couldn't ask the registry")
    expect(words(page.at_css("section#backups"))).to include("1 problem (pg_dump).", "op-works-backup.timer isn't running.", "Last backup Sun 13 Dec 03:00 UTC pg_dump, 584 MB, 1 database",
                                                                  "Restore test Failed")
    expect(page.text.squish).to include("No tables yet.", "Not read: shadetree_production_queue (too many connections)", "Not enough samples")
    get instance_path(vm, tab: "postgres", dialog: "restore_test")
    dump("postgres-restore-test-refused")
    expect(dialog.text.squish).to include("Test restore failed", "Not enough free disk for a restore test", "Free disk space on the instance")
    expect(dialog.css(".svc-df a").map(&:text)).to eq([ "Resize disk", "Done" ])
    expect(dialog.at_css(".svc-df a")["href"]).to eq(instance_path(vm, tab: "disks", dialog: "grow")) # the disk grows on the Disks tab

    PostgresRead.sole.update!(data: PostgresRead.sole.data.merge("latest_version" => "17.6", "dead" => [], "bloat" => [], "unused" => [], "sessions" => [
      { "pid" => 9, "database" => "shadetree_production", "application" => "", "state" => "active", "seconds" => 400, "statement" => "SELECT pg_sleep($1)" }
    ]))
    get instance_path(vm, tab: "postgres")
    expect(words(page.at_css(".tab > .figs > div"))).to eq("Version 17.6 The newest 17 minor")
    expect(page.css("section#hygiene li strong").map(&:text)).to eq([ "A query running for 6 min 40 s" ])

    InstanceService.sole.update!(services: InstanceService.sole.services.except("backup_agent"))
    get instance_path(vm, tab: "postgres")
    expect(page.at_css("section#backups").text.squish).to include("No backup policy on main", "Backups need the Backup bucket")
    InstanceService.sole.update!(services: InstanceService.sole.services.merge("backup_agent" => { "method" => "rsync" }))
    get instance_path(vm, tab: "postgres")
    expect(page.at_css("section#backups").text.squish).to include("backup_agent's method \"rsync\" isn't one the console knows")
  end

  describe "Refresh and Back up now" do
    before { services! }

    it "reads PostgreSQL again, once, with VM access and PostgreSQL on main" do
      post refresh_postgres_instance_path(vm)
      expect(flash[:alert]).to eq("Set up Instance access in Settings, Integrations first.")
      vm_access!
      expect { post refresh_postgres_instance_path(vm) }.to change(Run, :count).by(1)
      expect(response).to redirect_to(instance_path(vm, tab: "postgres"))
      expect(flash[:notice]).to eq("Reading shadetree's PostgreSQL.")
      expect(Run.last).to have_attributes(job_type: "postgres_read", parameters: { "tenant" => "shadetree", "instance" => "shadetree" }, started_by_id: operator.id)
      post refresh_postgres_instance_path(vm)
      expect(flash[:notice]).to eq("A read of shadetree's PostgreSQL is already on its way.")
      InstanceService.sole.update!(services: { "docker" => {} })
      post refresh_postgres_instance_path(vm)
      expect(flash[:alert]).to eq("shadetree has no PostgreSQL to read.")
    end

    it "starts the backup run with no confirmation, says which run, and says when one is already on its way" do
      post back_up_now_instance_path(vm)
      expect(flash[:alert]).to eq("Set up Instance access and the Backup bucket in Settings, Integrations first.")
      vm_access!
      bucket!
      expect { post back_up_now_instance_path(vm) }.to change(Run, :count).by(1)
      run = Run.last
      expect(run).to have_attributes(job_type: "backup_now", parameters: { "tenant" => "shadetree", "instance" => "shadetree" })
      expect(response).to redirect_to(instance_path(vm, tab: "postgres", dialog: "backup_started", run: run.id, anchor: "backups"))
      get instance_path(vm, tab: "postgres", dialog: "backup_started", run: run.id)
      dump("postgres-backup-started")
      expect(dialog.text.squish).to include("Backup started", "Started op-works-backup-diff.service on shadetree: see run ##{run.id}. The schedule is unchanged.")
      expect(dialog.text).not_to include("%") # no progress bar

      post back_up_now_instance_path(vm)
      expect(response).to redirect_to(instance_path(vm, tab: "postgres", dialog: "backup_busy", anchor: "backups"))
      get instance_path(vm, tab: "postgres", dialog: "backup_busy")
      expect(dialog.text.squish).to include("A backup is already running", "run ##{run.id}")
      InstanceService.sole.update!(services: InstanceService.sole.services.except("backup_agent"))
      post back_up_now_instance_path(vm)
      expect(flash[:alert]).to eq("shadetree has no backups set up.")
    end
  end

  describe "maintenance" do
    before do
      services!
      read!
    end

    it "confirms VACUUM ANALYZE, reindex and End session in dialogs, starts each as a run of only what the read listed, and shows its result" do
      get instance_path(vm, tab: "postgres", dialog: "vacuum", database: "shadetree_production_queue", schema: "public", table: "solid_queue_jobs")
      dump("postgres-vacuum")
      expect(dialog.at_css("h2").text).to eq("VACUUM ANALYZE solid_queue_jobs?")
      expect(dialog.css("#maintenance_scope option").map(&:text)).to eq([ "Table: solid_queue_jobs (shadetree_production_queue)", "Whole database: shadetree_production_queue" ])
      expect(dialog.text.squish).to include("Reclaims dead rows (31%, about 473 MB of the table)", "VACUUM (ANALYZE, VERBOSE) with a 2 h timeout")
      form = dialog.at_css("form")
      expect(form["action"]).to eq(maintain_postgres_instance_path(vm))

      post maintain_postgres_instance_path(vm), params: { maintenance: { action: "vacuum", database: "shadetree_production_queue", schema: "public", table: "solid_queue_jobs", scope: "table" } }
      expect(flash[:alert]).to eq("Set up Instance access in Settings, Integrations first.")
      vm_access!
      post maintain_postgres_instance_path(vm), params: { maintenance: { action: "vacuum", database: "shadetree_production_queue", schema: "public", table: "solid_queue_jobs", scope: "table" } }
      run = Run.last
      expect(run).to have_attributes(job_type: "postgres_maintenance", started_by_id: operator.id,
                                     parameters: { "tenant" => "shadetree", "instance" => "shadetree", "action" => "vacuum", "database" => "shadetree_production_queue", "schema" => "public", "table" => "solid_queue_jobs" })
      expect(response).to redirect_to(instance_path(vm, tab: "postgres", run: run.id, anchor: "hygiene"))
      get instance_path(vm, tab: "postgres", run: run.id)
      expect(dialog.text.squish).to include("VACUUM ANALYZE solid_queue_jobs started", "It hasn't started yet.")
      run.update!(state: "succeeded", summary: "VACUUM ANALYZE solid_queue_jobs: dead rows 31% → 0.2%.", started_at: now - 220.seconds, finished_at: now)
      get instance_path(vm, tab: "postgres", run: run.id)
      dump("postgres-vacuum-result")
      expect(dialog.text.squish).to include("VACUUM ANALYZE solid_queue_jobs finished", "dead rows 31% → 0.2%. Run ##{run.id} took 3 min 40 s.")
      run.update!(state: "failed", failure_reason: "refused", summary: nil)
      get instance_path(vm, tab: "postgres", run: run.id)
      expect(dialog.text.squish).to include("VACUUM ANALYZE solid_queue_jobs failed", "It ended failed (refused): the log says why.")

      post maintain_postgres_instance_path(vm), params: { maintenance: { action: "vacuum", database: "shadetree_production_queue", table: "solid_queue_jobs", scope: "database" } }
      expect(Run.last.parameters).not_to have_key("table")

      get instance_path(vm, tab: "postgres", dialog: "reindex", database: "shadetree_production", schema: "public", index: "index_jobs_on_status")
      dump("postgres-reindex")
      expect(dialog.css("#maintenance_scope option").map(&:text)).to eq([ "Index: index_jobs_on_status", "Every index of jobs" ])
      expect(dialog.text.squish).to include("about 391 MB may be freed", "Needs free disk for one more copy (about 1.01 GB")
      post maintain_postgres_instance_path(vm), params: { maintenance: { action: "reindex", database: "shadetree_production", schema: "public", index: "index_jobs_on_status", table: "jobs", scope: "index" } }
      expect(Run.last.parameters).to include("action" => "reindex", "index" => "index_jobs_on_status")
      expect(Run.last.parameters).not_to have_key("table")
      post maintain_postgres_instance_path(vm), params: { maintenance: { action: "reindex", database: "shadetree_production", schema: "public", index: "index_jobs_on_status", table: "jobs", scope: "table" } }
      expect(Run.last.parameters).to include("action" => "reindex", "table" => "jobs")
      expect(Run.last.parameters).not_to have_key("index")

      get instance_path(vm, tab: "postgres")
      get page.css("section#hygiene .it > a").find { _1.text == "End session" }["href"] # it names the session by pid, start and database
      dump("postgres-terminate")
      expect(dialog.at_css("h2").text).to eq("End session 48211?")
      expect(dialog.text.squish).to include("shadetree-job has been idle in a transaction for 14 min", "pg_terminate_backend(48211)")
      expect(dialog.at_css("input[name='maintenance[database]']")["value"]).to eq("shadetree_production_queue")
      post maintain_postgres_instance_path(vm), params: { maintenance: dialog.css("input[type=hidden]").to_h { [ _1["name"].delete_prefix("maintenance[").delete_suffix("]"), _1["value"] ] }.except("authenticity_token") }
      expect(Run.last.parameters).to include("action" => "terminate", "pid" => 48_211, "started" => (now - 1.hour).to_i, "database" => "shadetree_production_queue")
    end

    it "refuses what the last read didn't list, in the dialog and on the server, and parameters that don't check" do
      vm_access!
      get instance_path(vm, tab: "postgres", dialog: "vacuum", database: "shadetree_production", table: "users_secret")
      expect(dialog.at_css(".svc-callout").text).to eq("users_secret isn't a table the last read listed.")
      expect(dialog.at_css("button[type=submit]")["disabled"]).to eq("disabled")
      get instance_path(vm, tab: "postgres", dialog: "terminate", pid: 1)
      expect(dialog.at_css(".svc-callout").text).to eq("Session 1 isn't one the last read listed idle in a transaction.")
      expect { post maintain_postgres_instance_path(vm), params: { maintenance: { action: "vacuum", database: "shadetree_production", table: "users_secret" } } }.not_to change(Run, :count)
      expect(flash[:alert]).to eq("Nothing was run: users_secret isn't a table the last read listed.")
      post maintain_postgres_instance_path(vm), params: { maintenance: { action: "terminate", database: "x", pid: "abc", started: "1" } }
      expect(flash[:alert]).to eq("Nothing was run: Session 0 isn't one the last read listed idle in a transaction.")
      post maintain_postgres_instance_path(vm), params: { maintenance: { action: "reindex", database: "shadetree_production", scope: "table" } }
      expect(flash[:alert]).to eq("Nothing was run:  isn't a table the last read listed.")
      # A session in a database the console can't quote: no End session, and why, on the tab and in the dialog.
      odd = data["sessions"].first.merge("pid" => 48_400, "database" => "Odd DB")
      PostgresRead.sole.update!(data: PostgresRead.sole.data.merge("sessions" => [ odd ]))
      get instance_path(vm, tab: "postgres")
      expect(page.css("section#hygiene .it > a").map(&:text)).not_to include("End session")
      expect(page.at_css("section#hygiene").text).to include("Session 48400 is in \"Odd DB\", a database name the console can't check and quote", "WHERE pid = 48400 AND extract(epoch FROM backend_start)::bigint = #{odd['started']}")
      get instance_path(vm, tab: "postgres", dialog: "terminate", pid: 48_400, started: odd["started"], database: "Odd DB")
      expect(dialog.at_css(".svc-callout").text).to include("can't check and quote")
      allow(Runs::PostgresMaintenanceJob).to receive(:refusal).and_return(nil)
      post maintain_postgres_instance_path(vm), params: { maintenance: "x" }
      expect(flash[:alert]).to eq("Nothing was run: action is required and database is required.")
    end
  end

  describe "the minor upgrade" do
    let!(:totp_secret) { enrol_second_factor(operator).first }

    before do
      services!
      read!
      ServiceCheck.create!(tenant: "shadetree", name: "shadetree", run: run!("service_check", "succeeded"), state: "in_sync", checked_at: now)
    end

    it "asks for a second factor, refuses what can't be upgraded, and starts the run" do
      get instance_path(vm, tab: "postgres", dialog: "upgrade")
      dump("postgres-upgrade")
      expect(dialog.at_css("h2").text).to eq("Upgrade PostgreSQL to 17.7?")
      expect(dialog.text.squish).to include("Pulls postgres:17, rebuilds op-works/postgres-pgbackrest:17, and recreates the container.", "about 30 s")
      expect_second_factor_form(dialog.at_css("form"), "upgrade PostgreSQL on shadetree")

      post upgrade_postgres_instance_path(vm), params: { second_factor_code: "000000" }
      expect(response).to have_http_status(:forbidden)
      expect(Run.where(job_type: "postgres_upgrade")).to be_empty
      post upgrade_postgres_instance_path(vm), params: { second_factor_code: totp_code(totp_secret) }
      expect(flash[:alert]).to eq("Set up Instance access in Settings, Integrations first.")
      vm_access!
      post upgrade_postgres_instance_path(vm), params: { second_factor_code: totp_code(totp_secret, offset: 1) }
      run = Run.last
      expect(run).to have_attributes(job_type: "postgres_upgrade", parameters: { "tenant" => "shadetree", "instance" => "shadetree" }, started_by_id: operator.id)
      expect(response).to redirect_to(instance_path(vm, tab: "postgres", run: run.id))

      # Once a session is enough for it, so pressing it again must not queue another.
      %w[queued running].each do |state|
        run.update_columns(state:)
        post upgrade_postgres_instance_path(vm)
        expect(flash[:alert]).to eq("An upgrade of shadetree's PostgreSQL is already on its way.")
      end
      expect(Run.where(job_type: "postgres_upgrade").count).to eq(1)
      run.update_columns(state: "succeeded", finished_at: Time.current)
      post upgrade_postgres_instance_path(vm)
      expect(Run.where(job_type: "postgres_upgrade").count).to eq(2)

      PostgresRead.sole.update!(data: PostgresRead.sole.data.merge("latest_version" => "17.6"))
      travel_to now + 2.minutes
      post upgrade_postgres_instance_path(vm), params: { second_factor_code: totp_code(totp_secret) }
      expect(flash[:alert]).to eq("Nothing was upgraded: The last read found no newer minor version of postgres:17.")
      get instance_path(vm, tab: "postgres", dialog: "upgrade")
      expect(dialog.at_css(".svc-callout").text).to eq("The last read found no newer minor version of postgres:17.")
    end
  end

  describe "Restore, and Replace in two steps" do
    let!(:totp_secret) { enrol_second_factor(operator).first }

    before do
      services!
      read!
      backup_checks!
    end

    it "offers a new database by default, and for Replace what it overwrites, the backup first, the downtime, then the typed name and a new code" do
      get instance_path(vm, tab: "postgres", dialog: "restore")
      dump("postgres-restore-step1")
      form = dialog.at_css("form")
      expect(form["action"]).to eq(restore_instance_path(vm))
      expect(form.at_css("#restore_mode_new")["checked"]).to eq("checked")
      expect(words(dialog)).to include("A point in time Since Sun 22 Nov 02:42 UTC", "What it overwrites")
      expect(dialog.text.squish).to include("shadetree_production: 17.1 GB, 61 tables, at the last read",
                                            "a full backup of it is taken (the last took 41 min)", "kept as shadetree_production_before_<time>")
      get instance_path(vm, tab: "postgres", dialog: "restore", restore_mode: "replace", restore_time: "2026-12-16 13:50:00")
      dump("postgres-restore-replace")
      expect(dialog.at_css("#restore_mode_replace")["checked"]).to eq("checked")

      vm_access!
      bucket!
      post restore_instance_path(vm), params: { restore: { database: "shadetree_production", from: "time", time: "2026-12-16 13:50:00", zone: "UTC", mode: "replace", into: "ignored" } }
      expect(response).to have_http_status(:ok)
      dump("postgres-restore-step2")
      expect(Run.where(job_type: "restore")).to be_empty
      expect(dialog.at_css("h2").text).to eq("Replace shadetree_production?")
      expect(words(dialog)).to include("Restored to 16 Dec 2026 13:50:00 UTC", "Downtime About 43 min", "Type shadetree_production to confirm")
      expect(dialog.at_css("form")["data-confirm-name-expected-value"]).to eq("shadetree_production")
      expect(dialog.at_css(".svc-df a")["href"]).to eq(instance_path(vm, tab: "postgres", dialog: "restore", database: "shadetree_production", restore_mode: "replace", restore_time: "2026-12-16T13:50:00Z"))

      confirm = { restore: { database: "shadetree_production", time: "2026-12-16T13:50:00Z", zone: "UTC", mode: "replace", step: "confirm" } }
      SecondFactors.step_up(operator_session: OperatorSession.sole, code: totp_code(totp_secret, offset: -1), purpose: "approve") # which doesn't count for this
      expect_second_factor_form(dialog.at_css("form"), "replace database shadetree_production on shadetree", fill: { "confirm_name" => "shadetree_production" })
      post restore_instance_path(vm), params: confirm.merge(confirm_name: "shadetree", second_factor_code: totp_code(totp_secret))
      expect(response).to have_http_status(:unprocessable_content)
      expect(dialog.at_css("#confirm_name_error").text).to include("Nothing was done: type shadetree_production exactly to confirm.")
      post restore_instance_path(vm), params: confirm.merge(confirm_name: "shadetree_production", second_factor_code: "000000")
      expect(response).to have_http_status(:forbidden)
      expect(Run.where(job_type: "restore")).to be_empty

      post restore_instance_path(vm), params: confirm.merge(confirm_name: "shadetree_production", second_factor_code: totp_code(totp_secret))
      run = Run.last
      expect(run).to have_attributes(job_type: "restore", parameters: { "tenant" => "shadetree", "instance" => "shadetree", "database" => "shadetree_production",
                                                                        "time" => "2026-12-16 13:50:00", "mode" => "replace" })
      expect(response).to redirect_to(run_path(run))
      expect(flash[:notice]).to eq("Replacing shadetree_production on shadetree with its backup as at 16 Dec 2026 13:50:00 UTC.")
      post restore_instance_path(vm), params: confirm.merge(confirm_name: "shadetree_production", second_factor_code: totp_code(totp_secret, offset: 1))
      expect(flash[:alert]).to eq("Nothing was replaced: a restore on shadetree is already on its way.")
      expect(Run.where(job_type: "restore").count).to eq(1)
    end

    # VOLUME-REBUILD (review of #359): a rebuild holds the instance from its backup until its services are applied again.
    it "restores, upgrades and maintains nothing while a rebuild holds the instance" do
      vm_access!
      bucket!
      allow(RebuildRequest).to receive(:busy_refusal).and_return("shadetree is being rebuilt: run it once its services are applied again.")
      post restore_instance_path(vm), params: { restore: { database: "shadetree_production", from: "latest", mode: "new" } }
      expect(flash[:alert]).to eq("Nothing was restored: shadetree is being rebuilt: run it once its services are applied again.")
      post maintain_postgres_instance_path(vm), params: { maintenance: { action: "vacuum", database: "shadetree_production" } }
      expect(flash[:alert]).to eq("Nothing was run: shadetree is being rebuilt: run it once its services are applied again.")
      PostgresRead.sole.update!(data: PostgresRead.sole.data.merge("latest_version" => "17.9"))
      expect(Runs::PostgresUpgradeJob.refusal(vm)).to eq("shadetree is being rebuilt: run it once its services are applied again.")
      expect(Run.where(job_type: %w[restore postgres_maintenance])).to be_empty
    end

    it "restores into a new database in one step, leaves out a time when Latest is chosen, and refuses a bad time before step 2" do
      vm_access!
      bucket!
      post restore_instance_path(vm), params: { restore: { database: "shadetree_production", from: "latest", time: "2026-12-16 13:50:00", mode: "new" } }
      expect(Run.last.parameters).to eq("tenant" => "shadetree", "instance" => "shadetree", "database" => "shadetree_production")
      expect(flash[:notice]).to eq("Restoring shadetree_production into shadetree_production_restored on shadetree.")
      post restore_instance_path(vm), params: { restore: { database: "shadetree_production", time: "yesterday", mode: "replace" } }
      expect(flash[:alert]).to eq("Nothing was restored: the time must be as YYYY-MM-DD HH:MM:SS.")
    end

    it "asks for the time of a point in time, into a new database and for Replace, in both steps" do
      vm_access!
      bucket!
      chosen = -> { [ response.status, dialog.at_css("#restore_time_error")&.text, dialog.at_css("#restore_time[aria-invalid=true]").present?, dialog.css("input[type=radio][checked]").map { _1["id"] }, dialog.at_css("#restore_into")&.[]("value") ] }
      [ [ "new", {} ], [ "replace", {} ], [ "replace", { step: "confirm" } ] ].each do |mode, step|
        { "" => "Enter a time", " " => "Enter a time", "2026-11-22 02:41:59" => "This is before the oldest backup" }.each do |time, words|
          post restore_instance_path(vm), params: { restore: { database: "shadetree_production", from: "time", time: step.any? && time.present? ? time.sub(" ", "T") + "Z" : time, zone: "UTC", mode:, into: "copy", **step } }
          expect(chosen.call).to eq([ 422, words, true, [ "restore_from_time", "restore_mode_#{mode}" ], "copy" ])
        end
      end
      dump("postgres-restore-no-time")
      expect(Run.where(job_type: "restore")).to be_empty

      post restore_instance_path(vm), params: { restore: { database: "shadetree_production", from: "time", time: "2026-11-22 02:42:00", zone: "UTC", mode: "new" } }
      expect(Run.last.parameters).to include("time" => "2026-11-22 02:42:00")
    end

    it "takes no point in time while it isn't known when the oldest backup ended, and says so in place of since when" do
      vm_access!
      bucket!
      check = BackupCheck.find_by!(kind: "status")
      [ -> { check.update!(details: check.details.except("oldest_ended").merge("restore_from" => "2026-11-22T02:00:00Z")) }, -> { check.destroy! } ].each do |unknown|
        unknown.call
        get instance_path(vm, tab: "postgres", dialog: "restore")
        expect(words(dialog)).to include("A point in time Check backups first")
        expect(page.at_css("section#backups").text).not_to include("any moment since")
        post restore_instance_path(vm), params: { restore: { database: "shadetree_production", from: "time", time: "2026-12-16 13:50:00", zone: "UTC", mode: "new" } }
        expect([ response.status, dialog.at_css("#restore_time_error").text ]).to eq([ 422, "The oldest backup isn't known. Check backups first" ])
      end
      expect(Run.where(job_type: "restore")).to be_empty
    end

    it "goes by the last check that finished when the newest couldn't" do
      vm_access!
      bucket!
      BackupCheck.create!(tenant: vm.tenant, name: vm.name, kind: "status", state: "failed", summary: "The backup check couldn't finish.", checked_at: Time.current)
      get instance_path(vm, tab: "postgres", dialog: "restore")
      expect(words(dialog)).to include("A point in time Since Sun 22 Nov 02:42 UTC")
      post restore_instance_path(vm), params: { restore: { database: "shadetree_production", from: "time", time: "2026-12-16 13:50:00", zone: "UTC", mode: "new" } }
      expect(Run.where(job_type: "restore").sole.parameters["time"]).to eq("2026-12-16 13:50:00")
    end

    it "says the newest backup in Replace's second step when it was chosen, whatever time was typed before, and asks for no time" do
      vm_access!
      bucket!
      post restore_instance_path(vm), params: { restore: { database: "shadetree_production", from: "latest", time: "2026-12-16 13:50:00", mode: "replace" } }
      expect(words(dialog)).to include("Restored to The newest backup")
      fields = dialog.css("form input[name^='restore[']").to_h { [ _1["name"][/\[(.+)\]/, 1], _1["value"].to_s ] }
      expect(fields).to include("from" => "latest", "time" => "")
      post restore_instance_path(vm), params: { restore: fields, confirm_name: "shadetree_production", second_factor_code: totp_code(totp_secret) }
      expect(Run.last).to have_attributes(job_type: "restore", parameters: { "tenant" => "shadetree", "instance" => "shadetree", "database" => "shadetree_production", "mode" => "replace" })
    end

    it "shows the restore test's counted rows, and a pg_dump VM's latest dump with no point in time" do
      get instance_path(vm, tab: "postgres", dialog: "restore_test")
      dump("postgres-restore-test")
      expect(words(dialog)).to include("Test restore passed", "Restored the newest backup (pgbackrest) into a scratch server on shadetree", "took 4 min",
                                            "Databases shadetree_production, 61 tables", "jobs 1,238,904", "invoices 641,877", "users 48,112")
      expect(dialog.css(".svc-df a").map(&:text)).to eq([ "Open run ##{BackupCheck.find_by(kind: 'restore_test').run_id}", "Done" ])

      InstanceService.sole.update!(services: InstanceService.sole.services.merge("backup_agent" => { "method" => "pg_dump", "databases" => %w[shadetree_production], "interval" => "daily", "at" => "03:00" }))
      BackupCheck.where(kind: "status").update_all(details: { "shadetree_production" => { "name" => "x", "bytes" => 612_000_000, "at" => "2026-12-16T03:00:05Z" } })
      get instance_path(vm, tab: "postgres", dialog: "restore")
      dump("postgres-restore-pg-dump")
      expect(dialog.text.squish).to include("From the latest dump: today 03:00 UTC, 584 MB. pg_dump has no point in time.")
      expect(dialog.at_css("#restore_time")).to be_nil

      InstanceService.sole.update!(services: InstanceService.sole.services.except("backup_agent"))
      get instance_path(vm, tab: "postgres", dialog: "restore")
      expect(dialog.text).to include("There's no backup to restore from: backups aren't set up.")
      BackupCheck.delete_all
      get instance_path(vm, tab: "postgres", dialog: "restore_test")
      expect(dialog.text).to include("No restore test has run yet.")
    end

    # The console's own instance: what would take down the database its worker uses is refused; the rest stays.
    it "keeps the console's own database up: no upgrade, Replace or pgBackRest, and the reason in their place" do
      vm_access!
      bucket!
      InstanceService.sole.update!(services: InstanceService.sole.services.merge("backup_agent" => { "method" => "pg_dump", "databases" => %w[shadetree_production], "interval" => "daily", "at" => "03:00" }))
      BackupCheck.update_all(backup_method: "pg_dump") # it never had pgBackRest
      ServiceCheck.create!(tenant: "shadetree", name: "shadetree", run: run!("service_check", "succeeded"), state: "in_sync", checked_at: now)
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      get instance_path(vm, tab: "postgres")
      dump("console-postgres-tab")
      expect(page.at_css("#pg_upgrade")).to be_nil
      expect(page.at_css("#pg_upgrade_blocked").text).to eq("Runs this console: can't be upgraded")
      expect([ page.at_css("#postgres_kept")&.text, page.at_css("#edit_postgres"), page.at_css("#remove_postgres") ]).to eq([ "Runs this console: change it by hand", nil, nil ])
      expect(page.at_css("section#hygiene").text).not_to include("Upgrade from")
      expect(page.css("section#backups .bs").map(&:text)).to eq([ "Back up now", "Test restore", "Check backups now", "Edit schedule", "Restore" ])

      get instance_path(vm, tab: "postgres", dialog: "restore", restore_mode: "replace")
      dump("console-restore")
      expect(dialog.at_css("#restore_mode_replace")).to have_attributes(attributes: include("disabled"))
      expect([ dialog.at_css("#restore_mode_replace")["checked"], dialog.at_css("#restore_mode_new")["checked"] ]).to eq([ nil, "checked" ])
      expect(dialog.at_css("label:has(#restore_mode_replace)").text.squish).to eq("Replace shadetree_productionRuns this console: can't be replaced")

      expect(dialog.text).not_to include("What it overwrites")

      get instance_path(vm, tab: "postgres", dialog: "backup_settings")
      dump("console-backup-settings")
      expect(dialog.css("input[type=radio][disabled]").map { _1["value"] }).to eq(%w[pgbackrest])
      expect(dialog.at_css("label:has(#backup_policy_backup_method_pgbackrest)").text.squish).to eq("pgBackRestRuns this console: can't be chosen")

      # Refused on the server too, before a name or a code is asked for.
      post upgrade_postgres_instance_path(vm)
      expect(flash[:alert]).to eq("Nothing was upgraded: shadetree runs this console: the upgrade would restart the database it uses.")
      [ {}, { step: "confirm" } ].each do |step|
        post restore_instance_path(vm), params: { restore: { database: "shadetree_production", mode: "replace", **step } }
        expect(response).to have_http_status(:redirect)
        expect(flash[:alert]).to eq("Nothing was replaced: shadetree runs this console: replacing its database would cut the console off.")
      end
      post change_backups_instance_path(vm), params: { backup_policy: { backup_method: "pgbackrest", databases: "shadetree_production", at: "02:00" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(dialog.text).to include("pgBackRest would restart the database it uses")
      expect(Run.where(job_type: %w[restore postgres_upgrade service_propose])).to be_empty

      post restore_instance_path(vm), params: { restore: { database: "shadetree_production", mode: "new" } }
      expect(Run.last.job_type).to eq("restore")
    end

    it "edits the backup settings in a dialog that opens a change" do
      get instance_path(vm, tab: "postgres", dialog: "backup_settings")
      dump("postgres-backup-settings")
      expect(dialog.at_css("form")["action"]).to eq(change_backups_instance_path(vm))
      expect([ dialog.at_css("#backup_policy_backup_method_pgbackrest")["checked"], dialog.at_css("#backup_policy_restore_tables")["value"] ]).to eq([ "checked", "jobs, invoices, users" ])
      expect(dialog.text).not_to include("TLS")
    end
  end
end

require "rails_helper"

# The PostgreSQL tab's runs (SERVICE-TABS-POSTGRES) against stand-ins for git, ansible-inventory and ansible-playbook
# (which, like the real one, prints debug lines only when ok hosts are shown): the read, maintenance, the minor upgrade,
# Back up now, and Replace, on a tenant's own root.
RSpec.describe "PostgreSQL jobs" do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:now) { Time.utc(2026, 12, 16, 14, 2) }
  let(:host_name) { "shadetree-vm.hostilecity.net" }
  let(:vars) { { "postgres_app_databases" => %w[shadetree_production shadetree_production_queue], "postgres_app_user" => "shadetree" } }
  let!(:tenant) { new_tenant!("shadetree", root_written: true) }
  let!(:instance) { Instance.create!(tenant: "shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true) }
  let(:secret) { "hunter2-literal-secret" }
  let(:server) do
    { "version" => "17.6 (Debian 17.6-1.pgdg13+1)", "version_num" => 170_006, "started_at" => (now - 9.days).to_i, "connections" => 23, "max_connections" => 100,
      "data_checksums" => "off", "password_encryption" => "scram-sha-256", "databases" => [ [ "shadetree_production", 18_400_000_000 ], [ "shadetree_production_queue", 1_700_000_000 ] ],
      "sessions" => [ [ 48_211, "shadetree_production_queue", "shadetree-job", "idle in transaction", 840, "UPDATE solid_queue_jobs SET x = $1 WHERE id = $2", (now - 1.hour).to_i ],
                      [ 48_300, "shadetree_production", "shadetree-web", "active", 400, "SELECT * FROM users WHERE token = '#{secret}' AND id = 42", (now - 2.hours).to_i ] ] }
  end
  let(:production) do
    { "database" => "shadetree_production", "tables" => 61, "stats_reset" => (now - 41.days).to_i,
      "largest" => [ [ "public", "jobs", 1_240_000, 6_100_000_000, 1_200_000, 24_000, now.to_i - 600, now.to_i - 600 ], [ "public", "Odd Name", 1, 9_000_000_000, 1, 0, nil, nil ] ],
      "dead" => [], "bloat" => [ [ "public", "index_jobs_on_status", "jobs", 1_080_000_000, 410_000_000, 38.0 ] ],
      "unused" => [ [ "public", "index_invoices_on_legacy_number", "invoices", 280_000_000 ] ] }
  end
  let(:queue) do
    { "database" => "shadetree_production_queue", "tables" => 9, "stats_reset" => nil,
      "largest" => [ [ "public", "solid_queue_jobs", 2_100_000, 1_600_000_000, 1_400_000, 640_000, now.to_i - 6.days.to_i, now.to_i - 6.days.to_i ] ],
      "dead" => [ [ "public", "solid_queue_jobs", 1_400_000, 640_000, now.to_i - 6.days.to_i, 1_600_000_000 ] ], "bloat" => [], "unused" => [] }
  end

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def lines(run) = run.log_lines.pluck(:text)

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def host(more = {}) = fake.join("inventory.json").write({ "_meta" => { "hostvars" => { host_name => { "instance_tenant" => "shadetree", "instance_name" => "shadetree" }.merge(vars, more) } } }.to_json)

  # The play's output: each message a debug line, then the recap.
  def play(*messages, recap: "ok=5 changed=0 unreachable=0 failed=0")
    body = messages.map { "ok: [#{host_name}] => {\n    \"msg\": #{_1.to_json}\n}\n" }.join
    fake.join("out").write("#{body}PLAY RECAP ****\n#{host_name} : #{recap}\n")
  end

  def report(server: self.server, databases: [ production, queue ], image: "17.7")
    [ "OP_WORKS_POSTGRES_SERVER #{server.to_json}", *databases.map { "OP_WORKS_POSTGRES_DATABASE #{_1.to_json}" }, "OP_WORKS_POSTGRES_IMAGE #{image.to_json}" ]
  end

  def perform(job_type, **parameters)
    run = Runs.start!(job_type:, parameters: { tenant: "shadetree", instance: "shadetree" }.merge(parameters), actor: operator)
    Runs.job_classes.fetch(job_type).perform_now(run.id)
    run.reload
  end

  before do
    travel_to now
    infrastructure_app!("hostilecity/op-works", actor: operator)
    save("vm_access", { user: "engineer" }, ssh_key)
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], env: ENV.select { |k, _| k.start_with?("OP_WORKS_PG_", "OP_WORKS_RESTORE_") && k != "OP_WORKS_RESTORE_DUMPS" }, names: ENV.keys.sort }.to_json) }' -- "$(basename "$0")" "$@")
    { "git" => <<~SH, "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => %(if [ "$ANSIBLE_DISPLAY_OK_HOSTS" = True ]; then cat "#{fake}/out"; else grep -v '"msg":' "#{fake}/out"; fi) }.each do |tool, body|
      case "$1" in
        clone) mkdir -p "$8/ansible" ;;
        rev-parse) echo "#{'a' * 40}" ;;
      esac
    SH
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    [ Runs::PostgresReadJob, Runs::PostgresMaintenanceJob, Runs::PostgresUpgradeJob, Runs::BackupNowJob, Runs::RestoreJob ].each do |klass|
      stub_const("#{klass}::WORKSPACES", -> { workspaces.join("runs") })
      stub_const("#{klass}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    end
  end

  after do
    travel_back
    FileUtils.rm_rf([ fake, workspaces ])
  end

  describe Runs::PostgresReadJob do
    it "keeps the read with its time, the largest tables across databases, hygiene, and the registry's version, given no secret" do
      host
      play(*report)
      run = perform("postgres_read")
      expect(run).to have_attributes(state: "succeeded", summary: "PostgreSQL 17.6: 2 databases, 6 to look at.")
      read = PostgresRead.sole
      expect(read).to have_attributes(tenant: "shadetree", name: "shadetree", run:, read_at: now, version: "17.6", newer_version: "17.7", total_bytes: 20_100_000_000)
      expect(read.largest.map { _1["table"] }).to eq(%w[jobs solid_queue_jobs]) # "Odd Name" can't be named, so it isn't listed
      expect(read.dead.sole).to include("database" => "shadetree_production_queue", "table" => "solid_queue_jobs", "dead" => 640_000)
      expect(read.bloat.sole).to include("index" => "index_jobs_on_status", "bloat_pct" => 38.0)
      expect(read.unused.sole).to include("index" => "index_invoices_on_legacy_number", "since" => (now - 41.days).to_i)
      expect(read.data["tables"]).to eq("shadetree_production" => { "count" => 61, "stats_reset" => (now - 41.days).to_i }, "shadetree_production_queue" => { "count" => 9, "stats_reset" => nil })
      expect([ read.idle_sessions.sole["pid"], read.long_queries.sole["pid"] ]).to eq([ 48_211, 48_300 ])
      expect(calls.last["args"]).to include("postgres_read.yml")
      expect(calls.last["names"].grep(/OP_WORKS|PASSWORD|SECRET/)).to eq([]) # no password or key reaches the play

      # A literal the server didn't replace is replaced here: it reaches neither the stored read nor a page.
      expect(read.long_queries.sole["statement"]).to eq("SELECT * FROM users WHERE token = $1 AND id = $2")
      expect(read.data.to_json).not_to include(secret)
    end

    it "reads five databases, each with more to say than a line of the log holds" do
      host
      names = %w[shadetree_production shadetree_production_cache shadetree_production_queue shadetree_production_cable reports]
      unused = (1..60).map { [ "public", "index_invoices_on_a_column_that_nothing_asks_for_#{_1}", "invoices", 280_000_000 ] }
      messages = report(server: server.merge("databases" => names.map { [ _1, 1_000_000 ] }), databases: names.map { production.merge("database" => _1, "unused" => unused) })
      expect(messages[1..5].map { _1.to_json.length }).to all(be > RunLog::MAX_LINE)
      play(*messages)
      run = perform("postgres_read")
      expect([ run.state, run.summary ]).to match([ "succeeded", start_with("PostgreSQL 17.6: 5 databases, ") ])
      expect(PostgresRead.sole.databases.size).to eq(5)

      stub_const("RunLog::MAX_REPORT", 5_000)
      expect(lines(perform("postgres_read")).last).to eq("Failed: shadetree's PostgreSQL report is too long to read.")
    end

    it "keeps one row per instance, notes a database it couldn't read, and says when the registry couldn't be asked" do
      host
      play(*report)
      perform("postgres_read")
      play(*report(databases: [ production, { "database" => "shadetree_production_queue", "error" => "psql: FATAL: too many connections" } ], image: ""))
      run = perform("postgres_read")
      expect(run.summary).to eq("PostgreSQL 17.6: 2 databases, 4 to look at. Not read: shadetree_production_queue.")
      read = PostgresRead.sole
      expect([ read.run, read.newer_version, read.errors_by_database ]).to eq([ run, nil, { "shadetree_production_queue" => "psql: FATAL: too many connections" } ])
    end

    it "fails without changing the last read when the play didn't finish or printed another shape" do
      host
      play(*report, recap: "ok=1 changed=0 unreachable=1 failed=0")
      expect(lines(perform("postgres_read")).last).to eq("Failed: The read didn't finish: 1 unreachable, 0 failed.")
      [ [], [ "OP_WORKS_POSTGRES_SERVER nope" ], [ "OP_WORKS_POSTGRES_SERVER #{[ 1 ].to_json}" ],
        report(server: server.merge("connections" => "23")), report(server: server.merge("databases" => [ [ "Bad Name", 1 ] ])),
        report(server: server.merge("sessions" => [ [ "x" ] ])), report(databases: [ { "database" => "x y" } ]),
        report(databases: [ production.merge("largest" => [ [ "public", "t" ] ]) ]), report(databases: [ production.merge("bloat" => [ [ "public", "i", "t", "big", 1, 1 ] ]) ]) ].each do |messages|
        play(*messages)
        expect(perform("postgres_read").state).to eq("failed")
      end
      expect(lines(Run.last).last).to eq("Failed: The play's report isn't the shape postgres_read.yml prints.")
      expect(PostgresRead.count).to eq(0)
    end
  end

  describe Runs::PostgresMaintenanceJob do
    before do
      host
      play(*report)
      perform("postgres_read")
    end

    it "runs VACUUM ANALYZE on a listed table, with its names in the play's environment, and reads again" do
      play("OP_WORKS_PG_MAINTENANCE #{{ before: [ 1_400_000, 640_000 ], after: [ 1_400_000, 2_800 ] }.to_json}", recap: "ok=4 changed=1 unreachable=0 failed=0")
      run = perform("postgres_maintenance", action: "vacuum", database: "shadetree_production_queue", schema: "public", table: "solid_queue_jobs")
      expect(run).to have_attributes(state: "succeeded", summary: "VACUUM ANALYZE solid_queue_jobs: dead rows 31.4% → 0.2%.")
      expect(calls.last["args"]).to include("postgres_maintenance.yml")
      expect(calls.last["env"]).to eq("OP_WORKS_PG_ACTION" => "vacuum", "OP_WORKS_PG_DATABASE" => "shadetree_production_queue", "OP_WORKS_PG_SCHEMA" => "public",
                                      "OP_WORKS_PG_TABLE" => "solid_queue_jobs", "OP_WORKS_PG_INDEX" => "", "OP_WORKS_PG_PID" => "", "OP_WORKS_PG_STARTED" => "")
      expect(Run.last).to have_attributes(job_type: "postgres_read", started_by_type: "system")

      play("OP_WORKS_PG_MAINTENANCE #{{ before: [ 0, 0 ], after: [ 0, 0 ] }.to_json}")
      expect(perform("postgres_maintenance", action: "vacuum", database: "shadetree_production").summary).to eq("VACUUM ANALYZE the whole of shadetree_production: dead rows 0% → 0%.")
    end

    it "reindexes an index or its table concurrently, and says when there isn't room for a copy" do
      play("OP_WORKS_PG_MAINTENANCE #{{ before: 1_080_000_000, after: 670_000_000 }.to_json}")
      expect(perform("postgres_maintenance", action: "reindex", database: "shadetree_production", index: "index_jobs_on_status").summary)
        .to eq("Reindex index_jobs_on_status concurrently: 1.01 GB → 639 MB.")
      expect(perform("postgres_maintenance", action: "reindex", database: "shadetree_production", table: "jobs").summary).to eq("Reindex jobs concurrently: 1.01 GB → 639 MB.")
      fake.join("out").write("fatal: [#{host_name}]: FAILED! => {\n    \"assertion\": \"x\",\n    \"msg\": \"Not enough free disk to reindex: 400 MB free, and a copy of\\n1 GB needs that plus 10% and 1 GB.\"\n}\n" \
                             "PLAY RECAP ****\n#{host_name} : ok=2 changed=0 unreachable=0 failed=1\n")
      run = perform("postgres_maintenance", action: "reindex", database: "shadetree_production", index: "index_jobs_on_status")
      expect(run).to have_attributes(state: "failed", failure_reason: "refused")
      expect(lines(run).last).to eq("Failed: Not enough free disk to reindex: 400 MB free, and a copy of 1 GB needs that plus 10% and 1 GB.")
      play(recap: "ok=2 changed=1 unreachable=0 failed=1")
      expect(lines(perform("postgres_maintenance", action: "reindex", database: "shadetree_production", index: "index_jobs_on_status")).last)
        .to eq("Failed: Reindex index_jobs_on_status concurrently didn't finish: 0 unreachable, 1 failed: the log says why.")
    end

    let(:started) { (now - 1.hour).to_i }

    it "ends a session the read listed idle in a transaction, only while it still is" do
      play("OP_WORKS_PG_MAINTENANCE #{{ ended: true }.to_json}")
      expect(perform("postgres_maintenance", action: "terminate", database: "shadetree_production_queue", pid: 48_211, started: started).summary).to eq("Ended session 48211: its transaction was rolled back.")
      expect(calls.last["env"]).to include("OP_WORKS_PG_ACTION" => "terminate", "OP_WORKS_PG_PID" => "48211", "OP_WORKS_PG_STARTED" => started.to_s,
                                           "OP_WORKS_PG_DATABASE" => "shadetree_production_queue")
      play("OP_WORKS_PG_MAINTENANCE #{{ ended: false }.to_json}")
      run = perform("postgres_maintenance", action: "terminate", database: "shadetree_production_queue", pid: "48211", started: started.to_s)
      expect([ run.failure_reason, lines(run).last ]).to eq([ "refused", "Failed: Session 48211 is no longer idle in a transaction: nothing was ended." ])
      [ "nothing", "OP_WORKS_PG_MAINTENANCE [1]", "OP_WORKS_PG_MAINTENANCE {" ].each do |message|
        play(message)
        expect(perform("postgres_maintenance", action: "terminate", database: "shadetree_production_queue", pid: 48_211, started:).state).to eq("failed")
      end
    end

    it "refuses a name or session the last read didn't list, or parameters that don't fit the action, before anything runs" do
      { { table: "users" } => "users isn't a table the last read listed.", { database: "other" } => "other isn't a database the last read listed." }.each do |more, refusal|
        run = perform("postgres_maintenance", action: "vacuum", database: "shadetree_production", **more)
        expect([ run.failure_reason, lines(run).last ]).to eq([ "refused", "Failed: #{refusal}" ])
      end
      expect(lines(perform("postgres_maintenance", action: "reindex", database: "shadetree_production", index: "nope")).last).to eq("Failed: nope isn't an index the last read listed.")
      expect(lines(perform("postgres_maintenance", action: "reindex", database: "shadetree_production", table: "users")).last).to eq("Failed: users isn't a table the last read listed.")
      expect(lines(perform("postgres_maintenance", action: "terminate", database: "postgres", pid: 48_300, started:)).last).to eq("Failed: Session 48300 isn't one the last read listed idle in a transaction.")
      # A pid the read listed, in another database or started at another time, is another session.
      expect(lines(perform("postgres_maintenance", action: "terminate", database: "postgres", pid: 48_211, started:)).last).to eq("Failed: Session 48211 isn't one the last read listed idle in a transaction.")
      expect(lines(perform("postgres_maintenance", action: "terminate", database: "shadetree_production_queue", pid: 48_211, started: started + 1)).last)
        .to eq("Failed: Session 48211 isn't one the last read listed idle in a transaction.")
      odd = server["sessions"].first.dup.tap { _1[0] = 48_400; _1[1] = "Odd DB" }
      play(*report(server: server.merge("sessions" => [ odd ])))
      perform("postgres_read")
      expect(described_class.refusal(PostgresRead.sole, "action" => "terminate", "database" => "postgres", "pid" => 48_400, "started" => started))
        .to eq("Session 48400 is in \"Odd DB\", a database name the console can't check and quote, so it can't end it. End it by hand: docker exec -u postgres postgres " \
               "psql -c \"SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid = 48400 AND extract(epoch FROM backend_start)::bigint = #{started} " \
               "AND state LIKE 'idle in transaction%'\".")
      # No command from numbers that aren't whole and positive.
      [ { "pid" => 7, "started" => nil }, { "pid" => "7; DROP", "started" => started }, { "pid" => 7, "started" => -1 } ].each do |odd_session|
        expect(described_class.unquotable(odd_session.merge("database" => "Odd DB"))).to end_with("Refresh, and end it by hand with pg_terminate_backend if it is still idle in a transaction.")
      end
      PostgresRead.sole.update!(read_at: now - 3.hours)
      expect(lines(perform("postgres_maintenance", action: "vacuum", database: "shadetree_production")).last).to eq("Failed: The last read is from 16 Dec 11:02 UTC, over two hours ago: press Refresh first.")
      PostgresRead.delete_all
      expect(lines(perform("postgres_maintenance", action: "vacuum", database: "shadetree_production")).last).to eq("Failed: PostgreSQL hasn't been read yet: press Refresh first.")

      base = { tenant: "shadetree", instance: "shadetree", database: "shadetree_production" }
      { { action: "vacuum", index: "i" } => { "index" => "isn't a VACUUM's" }, { action: "vacuum", pid: 1 } => { "pid" => "isn't a VACUUM's" },
        { action: "reindex" } => { "table" => "or an index, not both or neither" }, { action: "reindex", table: "t", index: "i" } => { "table" => "or an index, not both or neither" },
        { action: "reindex", index: "i", pid: 1 } => { "pid" => "isn't a reindex's" }, { action: "terminate" } => { "pid" => "and started are required" }, { action: "terminate", pid: 1 } => { "pid" => "and started are required" },
        { action: "terminate", pid: 1, started: 1, table: "t" } => { "table" => "isn't ending a session's" }, { action: "drop" } => { "action" => "must be one of vacuum, reindex, terminate" },
        { action: "terminate", pid: 0 } => { "pid" => "must be a whole number from 1 to 2147483647" }, { action: "terminate", pid: 2**31 } => { "pid" => "must be a whole number from 1 to 2147483647" } }.each do |more, errors|
        expect { Runs.start!(job_type: "postgres_maintenance", parameters: base.merge(more), actor: operator) }.to raise_error(Runs::Refused) { expect(_1.errors).to eq(errors) }
      end
    end
  end

  describe Runs::PostgresUpgradeJob do
    let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }

    before do
      StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
      InstanceService.create!(tenant: "shadetree", name: "shadetree", state: "generated", commit_sha: "a" * 40, synced_at: now,
                              services: { "docker" => {}, "postgres" => { "app_user" => "shadetree", "app_databases" => %w[shadetree_production], "app_password" => { "secret" => "APP_DB" } } })
      ServiceSecret.put!(name: "APP_DB", value: "the app's database password", actor: operator)
      host
      play(*report)
      perform("postgres_read")
    end

    def checked(state, at: now) = ServiceCheck.create!(tenant: "shadetree", name: "shadetree", run: Run.last, state:, checked_at: at)

    it "applies the postgres and backup_agent roles with postgres_pull and backup_agent_rebuild, then reads again" do
      checked("in_sync")
      host("postgres_app_password" => "{{ lookup('env', 'APP_DB') }}")
      play(recap: "ok=40 changed=3 unreachable=0 failed=0")
      run = perform("postgres_upgrade")
      expect(run).to have_attributes(state: "succeeded", summary: "Pulled postgres:17 again and applied PostgreSQL (3 tasks changed), from 17.6. A read was started: the tab shows the version it finds.")
      args = calls.last["args"]
      expect(args.first).to eq("playbook.yml")
      expect(args.each_cons(2).to_a).to include([ "--tags", "postgres,backup_agent" ], [ "--extra-vars", { "postgres_pull" => true, "backup_agent_rebuild" => true }.to_json ])
      expect(args).not_to include("--check")
      expect(calls.last["names"]).to include("APP_DB")
      expect(lines(run).join).not_to include("the app's database password")
      expect(Run.last.job_type).to eq("postgres_read")

      play(recap: "ok=4 changed=1 unreachable=0 failed=1")
      expect(lines(perform("postgres_upgrade")).last).to eq("Failed: The upgrade didn't finish: 0 unreachable, 1 failed: the log says why.")
    end

    it "never runs on the console's own instance, whose database the worker uses" do
      checked("in_sync")
      expect(described_class.refusal(Instance.current.find_by!(name: "shadetree"))).to be_nil
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      before = calls.size
      run = perform("postgres_upgrade")
      expect(run).to have_attributes(state: "failed", failure_reason: "refused")
      expect(lines(run).last).to include("shadetree runs this console: the upgrade would restart the database it uses.")
      expect(calls.size).to eq(before)
    end

    it "refuses without a newer version, a current read, an Ansible check in step, or while a services change is open" do
      expect(lines(perform("postgres_upgrade")).last).to eq("Failed: The last Ansible check of shadetree is missing: check its services first, so the upgrade applies only the image.")
      checked("drifted")
      expect(described_class.refusal(instance)).to eq("The last Ansible check of shadetree is drifted: check its services first, so the upgrade applies only the image.")
      ServiceCheck.delete_all
      checked("in_sync", at: now - 25.hours)
      expect(described_class.refusal(instance)).to eq("The last Ansible check of shadetree is from 15 Dec 13:02 UTC: check its services again first, so the upgrade applies only the image.")
      checked("in_sync", at: now - 1.hour)
      applied = ChangeRequest.propose!(root: "shadetree", title: "Services", kind: "services", actor: operator,
                                       files: [ { "services" => { "name" => "shadetree", "services" => { "docker" => {} } } } ])
      applied.update!(state: "applied", merged_at: now - 2.hours, apply_run: Run.create!(job_type: "service_apply", parameters: { "tenant" => "shadetree" }, root: "shadetree",
                                                                                        state: "succeeded", finished_at: now - 30.minutes, **Run.starter_columns(operator)))
      expect(described_class.refusal(instance)).to eq("The last Ansible check of shadetree is from 16 Dec 13:02 UTC: check its services again first, so the upgrade applies only the image.")
      checked("in_sync")
      change = ChangeRequest.propose!(root: "shadetree", title: "Services", kind: "services", actor: operator,
                                      files: [ { "services" => { "name" => "shadetree", "services" => { "docker" => {} } } } ])
      expect(described_class.refusal(instance)).to eq("Change ##{change.id} for shadetree's services is still open.")
      change.update!(state: "rejected")
      expect(described_class.refusal(instance)).to be_nil
      PostgresRead.sole.update!(data: PostgresRead.sole.data.merge("latest_version" => "17.6"))
      expect(described_class.refusal(instance)).to eq("The last read found no newer minor version of postgres:17.")
      PostgresRead.delete_all
      expect(described_class.refusal(instance)).to eq("PostgreSQL hasn't been read yet: press Refresh first.")
      expect(described_class.refusal(nil)).to eq("It isn't a current instance.")
    end
  end

  describe Runs::BackupNowJob do
    let(:units) { { "pg_dump" => "op-works-backup.service", "pgbackrest" => "op-works-backup-diff.service" } }

    it "starts the method's unit, waits for it, says how long it took and starts the usual backup check" do
      host("backup_agent_method" => "pgbackrest", "backup_agent_databases" => %w[shadetree_production])
      play("OP_WORKS_BACKUP_NOW #{{ unit: 'op-works-backup-diff.service', result: 'success', started: now.to_i - 372, ended: now.to_i }.to_json}", recap: "ok=5 changed=1 unreachable=0 failed=0")
      run = perform("backup_now")
      expect(run).to have_attributes(state: "succeeded", summary: "A pgBackRest differential finished in 6 minutes and 12 seconds. A backup check was started: the tab shows its size from there.")
      expect(calls.last["args"]).to include("backup_now.yml")
      expect(Run.last).to have_attributes(job_type: "backup_check", started_by_type: "system")

      host("backup_agent_method" => "pg_dump", "backup_agent_databases" => %w[shadetree_production])
      Run.where(job_type: "backup_check").update_all(state: "succeeded", failure_reason: nil)
      play("OP_WORKS_BACKUP_NOW #{{ unit: 'op-works-backup.service', result: 'exit-code', started: now.to_i - 5, ended: now.to_i }.to_json}")
      run = perform("backup_now")
      expect([ run.failure_reason, lines(run).last ]).to eq([ "exit_status", "Failed: A pg_dump of each database failed (op-works-backup.service: exit-code). A backup check was started." ])
    end

    it "is refused while a backup runs, saying which since when, and fails on no policy or an odd report" do
      host("backup_agent_method" => "pgbackrest", "backup_agent_databases" => %w[shadetree_production])
      play("OP_WORKS_BACKUP_NOW_BUSY #{[ 'op-works-backup-full.service', now.to_i - 240 ].to_json}", recap: "ok=2 changed=0 unreachable=0 failed=1")
      run = perform("backup_now")
      expect([ run.failure_reason, lines(run).last ]).to eq([ "refused", "Failed: A backup is already running (op-works-backup-full.service started 16 Dec 13:58 UTC). Wait for it to end, then back up again if you still need to." ])
      play("OP_WORKS_BACKUP_NOW_BUSY #{[ 'op-works-backup.service', 0 ].to_json}", recap: "ok=2 changed=0 unreachable=0 failed=1")
      expect(lines(perform("backup_now")).last).to eq("Failed: A backup is already running (op-works-backup.service). Wait for it to end, then back up again if you still need to.")
      play("OP_WORKS_BACKUP_NOW_BUSY nope", recap: "ok=2 changed=0 unreachable=0 failed=1")
      expect(lines(perform("backup_now")).last).to eq("Failed: A backup is already running. Wait for it to end, then back up again if you still need to.")
      play(recap: "ok=2 changed=0 unreachable=1 failed=0")
      expect(lines(perform("backup_now")).last).to eq("Failed: The backup didn't start: 1 unreachable, 0 failed: the log says why.")
      [ "nothing", "OP_WORKS_BACKUP_NOW [1]", "OP_WORKS_BACKUP_NOW {" ].each do |message|
        play(message)
        expect(perform("backup_now").state).to eq("failed")
      end
      host
      expect(lines(perform("backup_now")).last).to eq("Failed: shadetree has no backup policy on main")
    end

    # Back up and rebuild (VOLUME-REBUILD; owner, 2026-12-21): once the backup succeeds, the worker opens the rebuild,
    # every refusal checked again; refused, nothing is opened and the run says why.
    describe "for a rebuild" do
      let(:change) { instance_double(ChangeRequest, id: 77) }
      let(:request) { instance_double(RebuildRequest, submit!: change) }

      before do
        host("backup_agent_method" => "pg_dump", "backup_agent_databases" => %w[shadetree_production])
        play("OP_WORKS_BACKUP_NOW #{{ unit: 'op-works-backup.service', result: 'success', started: now.to_i - 5, ended: now.to_i }.to_json}")
        allow(RebuildRequest).to receive(:new).and_return(request)
        OperatorAllowlistEntry.allow!(operator.email)
      end

      it "opens the rebuild's change for whoever clicked, with the confirmation typed, once the backup succeeds" do
        digest = RebuildRequest.confirmed_digest([ "Docker data root" ])
        run = perform("backup_now", rebuild: "rebuild", confirm_name: "shadetree", confirmed_data: digest)
        expect(run).to have_attributes(state: "succeeded", summary: end_with("A backup check was started: the tab shows its size from there. Opened the rebuild, change #77."))
        expect(RebuildRequest).to have_received(:new).with(instance:, confirm_name: "shadetree", confirmed_digest: digest, gate: run)
        expect(request).to have_received(:submit!).with(actor: operator)
        expect(lines(run)).to include("Opened the rebuild of shadetree, change #77: approve its plan to rebuild.")
        expect(perform("backup_now").summary).not_to include("Opened") # a plain Back up now opens nothing
        expect(request).to have_received(:submit!).once
      end

      it "opens nothing when the backup fails, or a refusal applies now, saying why" do
        play("OP_WORKS_BACKUP_NOW #{{ unit: 'op-works-backup.service', result: 'exit-code', started: now.to_i - 5, ended: now.to_i }.to_json}")
        expect(perform("backup_now", rebuild: "rebuild").state).to eq("failed")
        expect(request).not_to have_received(:submit!)

        play("OP_WORKS_BACKUP_NOW #{{ unit: 'op-works-backup.service', result: 'success', started: now.to_i - 5, ended: now.to_i }.to_json}")
        allow(request).to receive_messages(submit!: nil, errors: ActiveModel::Errors.new(RebuildRequest.allocate).tap { _1.add(:base, "shadetree is protected.") })
        run = perform("backup_now", rebuild: "rebuild")
        expect([ run.state, run.failure_reason, run.failure_said ]).to eq([ "failed", "refused", "The backup succeeded, but the rebuild wasn't opened: shadetree is protected." ])
        instance.update!(removed_at: Time.current)
        expect(perform("backup_now", rebuild: "rebuild").failure_said).to eq("The backup succeeded, but the rebuild wasn't opened: shadetree isn't an instance in shadetree now.")
      end

      it "opens nothing for whoever clicked once they are no longer on the allowlist (review of #359)" do
        OperatorAllowlistEntry.disallow!(operator.email)
        run = perform("backup_now", rebuild: "rebuild")
        expect(run.failure_said).to eq("The backup succeeded, but the rebuild wasn't opened: whoever started it is no longer on the allowlist.")
        expect(request).not_to have_received(:submit!)
      end
    end
  end

  describe "Replace (Runs::RestoreJob, mode replace)" do
    def replace(**more) = perform("restore", database: "shadetree_production", mode: "replace", **more)

    it "restores beside the original, then has the play take a full backup and swap the names, keeping the original, with time for all three" do
      host("backup_agent_method" => "pgbackrest", "backup_agent_databases" => %w[shadetree_production])
      allow(Runs::Command).to receive(:new).and_call_original
      play("OP_WORKS_RESTORE_STOPPED", "OP_WORKS_RESTORE_REPLACED", recap: "ok=20 changed=9 unreachable=0 failed=0")
      run = replace(time: "2026-12-16 13:50:00")
      expect(run).to have_attributes(state: "succeeded", summary: "Replaced shadetree_production on shadetree with its backup as at 2026-12-16 13:50:00 UTC, after a full backup. " \
                                                                  "The database it replaced is kept as shadetree_production_before_202612161402, taking no connections: drop it once the app is right.")
      expect(calls.last["env"]).to eq("OP_WORKS_RESTORE_DATABASE" => "shadetree_production", "OP_WORKS_RESTORE_INTO" => "shadetree_production_restoring",
                                      "OP_WORKS_RESTORE_TIME" => "2026-12-16 13:50:00", "OP_WORKS_RESTORE_MODE" => "replace", "OP_WORKS_RESTORE_KEEP" => "shadetree_production_before_202612161402",
                                      "OP_WORKS_RESTORE_DEADLINE" => (now + Runs::RestoreJob::REPLACE_TIMEOUT).to_i.to_s)
      expect(Runs::Command).to have_received(:new).with(anything, hash_including(timeout: Runs::RestoreJob::REPLACE_TIMEOUT)).at_least(:once)
      expect(Runs::RestoreJob::REPLACE_TIMEOUT).to be > (Runs::RestoreJob::ANSIBLE_TIMEOUT + 6.hours)
    end

    it "never replaces on the console's own instance, but restores beside the original there" do
      host("backup_agent_method" => "pgbackrest", "backup_agent_databases" => %w[shadetree_production])
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      run = replace
      expect(run).to have_attributes(state: "failed", failure_reason: "refused")
      expect(lines(run).last).to include("shadetree runs this console: replacing its database would cut the console off. Nothing was replaced")
      expect(fake.join("calls")).not_to exist
      play(recap: "ok=20 changed=9 unreachable=0 failed=0")
      expect(perform("restore", database: "shadetree_production").state).to eq("succeeded")
    end

    it "says what was left when it stopped: nothing replaced, part-way, a name taken, or room" do
      host("backup_agent_method" => "pgbackrest", "backup_agent_databases" => %w[shadetree_production])
      play("OP_WORKS_RESTORE_STOPPED", "OP_WORKS_RESTORE_NOT_REPLACED", recap: "ok=9 changed=4 unreachable=0 failed=1")
      expect(lines(replace).last).to eq("Failed: Nothing was replaced: 0 unreachable, 1 failed: shadetree_production takes connections as before, and the restored copy is kept as shadetree_production_restoring.")
      play("OP_WORKS_RESTORE_BUSY #{[ 'op-works-backup-full.service', now.to_i - 240 ].to_json}", recap: "ok=2 changed=0 unreachable=0 failed=1")
      expect(lines(replace).last).to eq("Failed: A backup is running (op-works-backup-full.service, started 16 Dec 13:58 UTC): nothing was made or changed. Try again once it ends.")
      play("OP_WORKS_RESTORE_BUSY #{[ 'op-works-backup.service', 0 ].to_json}", "OP_WORKS_RESTORE_NOT_REPLACED", recap: "ok=9 changed=4 unreachable=0 failed=1")
      expect(lines(replace).last).to eq("Failed: A backup is running (op-works-backup.service): nothing was replaced. Try again once it ends; the restored copy is kept as shadetree_production_restoring.")
      fake.join("out").write("fatal: [#{host_name}]: FAILED! => {\n    \"msg\": \"OP_WORKS_RESTORE_NO_TIME The restore took too long.\"\n}\n" \
                             "ok: [#{host_name}] => {\n    \"msg\": \"OP_WORKS_RESTORE_NOT_REPLACED\"\n}\nPLAY RECAP ****\n#{host_name} : ok=9 changed=4 unreachable=0 failed=1\n")
      expect(lines(replace).last).to eq("Failed: The restore took too long to leave time for the full backup before the run's deadline: nothing was replaced, " \
                                        "shadetree_production was never cut off, and the restored copy is kept as shadetree_production_restoring.")
      play("OP_WORKS_RESTORE_STOPPED", recap: "ok=9 changed=4 unreachable=1 failed=0")
      expect(lines(replace).last).to eq("Failed: The replace stopped part-way: 1 unreachable, 0 failed, after shadetree_production stopped taking connections: follow the runbook to finish or undo it (docs/runbooks/console-setup.md).")
      play("OP_WORKS_RESTORE_EXISTS", recap: "ok=1 changed=0 unreachable=0 failed=1")
      expect(lines(replace).last).to eq("Failed: A database named shadetree_production_restoring or shadetree_production_before_202612161402 exists on shadetree: drop it first. Nothing was made or changed.")
      fake.join("out").write("fatal: [#{host_name}]: FAILED! => {\n    \"msg\": \"Not enough free disk to restore shadetree_production: 2 GB free on /.\"\n}\n" \
                             "PLAY RECAP ****\n#{host_name} : ok=2 changed=0 unreachable=0 failed=1\n")
      expect(lines(replace).last).to eq("Failed: Not enough free disk to restore shadetree_production: 2 GB free on /.")
      expect { Runs.start!(job_type: "restore", parameters: { tenant: "shadetree", instance: "shadetree", database: "shadetree_production", mode: "replace", into: "x" }, actor: operator) }
        .to raise_error(Runs::Refused) { expect(_1.errors).to eq("into" => "is chosen by the console when replacing") }
    end
  end

  describe "a restore test with no room (Runs::RestoreTestJob)" do
    before do
      save("backup_bucket", { bucket: "op-works-backups" }, BackupBundle.credential)
      stub_const("Runs::RestoreTestJob::WORKSPACES", -> { workspaces.join("runs") })
      stub_const("Runs::RestoreTestJob::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    end

    it "fails with the play's words, which say what to free, and records them as the test's result" do
      host("backup_agent_method" => "pgbackrest", "backup_agent_databases" => %w[shadetree_production])
      fake.join("out").write("fatal: [#{host_name}]: FAILED! => {\n    \"msg\": \"Not enough free disk for a restore test: 14 GB free, and a copy of 18 GB needs that plus 10% and 5 GB.\"\n}\n" \
                             "PLAY RECAP ****\n#{host_name} : ok=3 changed=0 unreachable=0 failed=1\n")
      run = perform("restore_test")
      expect(run.failure_reason).to eq("refused")
      expect(BackupCheck.sole).to have_attributes(kind: "restore_test", state: "failed", summary: "Not enough free disk for a restore test: 14 GB free, and a copy of 18 GB needs that plus 10% and 5 GB.")
    end
  end

  describe PostgresReadsJob do
    it "starts a read of each current instance with postgres on main, once, and none without VM access" do
      InstanceService.create!(tenant: "shadetree", name: "shadetree", state: "generated", services: { "postgres" => {} }, commit_sha: "a" * 40, synced_at: now)
      InstanceService.create!(tenant: "shadetree", name: "gone", state: "generated", services: { "postgres" => {} }, commit_sha: "a" * 40, synced_at: now)
      InstanceService.create!(tenant: "shadetree", name: "web", state: "generated", services: { "docker" => {} }, commit_sha: "a" * 40, synced_at: now)
      expect { described_class.perform_now }.to change(Run, :count).by(1)
      expect(Run.last).to have_attributes(job_type: "postgres_read", root: "shadetree", parameters: { "tenant" => "shadetree", "instance" => "shadetree" })
      expect { described_class.perform_now }.not_to change(Run, :count)
      Integration.for("vm_access").destroy!
      Run.update_all(state: "succeeded")
      expect { described_class.perform_now }.not_to change(Run, :count)
    end
  end
end

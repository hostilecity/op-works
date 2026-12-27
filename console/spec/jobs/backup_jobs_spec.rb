require "rails_helper"

# Backup checks and restore tests (P5-RUNS, FR-5.4, AC-5.3) against stand-ins for git, ansible-inventory and
# ansible-playbook (which, like the real one, prints debug lines only when ok hosts are shown), and a stubbed bucket. age is real: the dumps are encrypted to the bundle's identity.
RSpec.describe "Backup jobs" do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:api) { "https://storage.googleapis.com/storage/v1/b/op-works-backups/o" }
  let(:now) { Time.utc(2026, 12, 7, 6, 10) }
  let(:pg_dump) { { "backup_agent_method" => "pg_dump", "backup_agent_databases" => %w[shadetree_production], "backup_agent_interval" => "daily" } }
  let(:pgbackrest) { { "backup_agent_method" => "pgbackrest", "backup_agent_databases" => %w[shadetree_production] } }
  let(:units) { "Id=op-works-backup.timer\nActiveState=active\nResult=success\n\nId=op-works-backup.service\nActiveState=inactive\nResult=success\n\nId=op-works-backup-full.timer\nActiveState=active\nResult=success\n\nId=op-works-backup-diff.timer\nActiveState=active\nResult=success" }

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def lines(run) = run.log_lines.pluck(:text)

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def host(vars) = fake.join("inventory.json").write({ "_meta" => { "hostvars" => { "shadetree-vm.hostilecity.net" => { "instance_tenant" => "legacy/shadetree", "instance_name" => "shadetree" }.merge(vars) } } }.to_json)

  def play(marker, report, recap: "ok=5 changed=0 unreachable=0 failed=0")
    msg = report.is_a?(String) ? report : "#{marker} #{report.to_json}"
    fake.join("out").write("ok: [shadetree-vm.hostilecity.net] => {\n    \"msg\": #{msg.to_json}\n}\nPLAY RECAP ****\nshadetree-vm.hostilecity.net : #{recap}\n")
  end

  def objects(period, names) = stub_request(:get, api).with(query: hash_including("prefix" => "pgdump/#{period}/shadetree/shadetree_production/")).to_return(json({ items: names }))

  def json(body, status: 200) = { status:, body: body.to_json, headers: { "Content-Type" => "application/json" } }

  def run!(job_type, klass)
    run = Runs.start_once!(job_type, tenant: "legacy/shadetree", name: "shadetree", actor: operator)
    klass.perform_now(run.id)
    run.reload
  end

  before do
    travel_to now
    infrastructure_app!("hostilecity/op-works", actor: operator)
    save("vm_access", { user: "engineer" }, ssh_key)
    save("backup_bucket", { bucket: "op-works-backups" }, BackupBundle.credential)
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], restore: ENV.select { |k, _| k.start_with?("OP_WORKS_RESTORE_") && k != "OP_WORKS_RESTORE_DUMPS" }, dumps: (Dir.children(ENV["OP_WORKS_RESTORE_DUMPS"]).sort.to_h { |n| [n, File.read(File.join(ENV["OP_WORKS_RESTORE_DUMPS"], n))] } if ENV["OP_WORKS_RESTORE_DUMPS"]) }.to_json) }' -- "$(basename "$0")" "$@")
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
    [ Runs::BackupCheckJob, Runs::RestoreTestJob, Runs::RestoreJob ].each do |klass|
      stub_const("#{klass}::WORKSPACES", -> { workspaces.join("runs") })
      stub_const("#{klass}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    end
    stub_request(:post, "https://oauth2.googleapis.com/token").to_return(json({ access_token: "ya29.reader-token-EXAMPLE" }))
    %w[daily weekly monthly].each { objects(_1, []) }
  end

  after do
    travel_back
    FileUtils.rm_rf([ fake, workspaces ])
  end

  describe Runs::BackupCheckJob do
    def check = run!("backup_check", described_class)

    it "finds pg_dump current from the bucket's newest dump, with the timer running" do
      host(pg_dump)
      play("OP_WORKS_BACKUPS", { "units" => units, "succeeded" => [] })
      objects("daily", [ { name: "pgdump/daily/shadetree/shadetree_production/20261206T020001Z.dump.age", size: "1024", updated: "2026-12-06T02:00:05Z" },
                         { name: "pgdump/daily/shadetree/shadetree_production/20261207T020001Z.dump.age", size: "2048", updated: "2026-12-07T02:00:05Z" } ])
      run = check
      expect(run).to have_attributes(state: "succeeded", summary: "Backups are current (pg_dump, newest 2026-12-07 02:00:05 UTC).")
      found = BackupCheck.sole
      expect(found).to have_attributes(kind: "status", state: "ok", backup_method: "pg_dump", last_backup_at: Time.utc(2026, 12, 7, 2, 0, 5), problems: [])
      expect(found.details.dig("shadetree_production", "bytes")).to eq(2048)
      expect(calls.last["args"]).to include("backups.yml")
      expect(lines(run).join).not_to include("ya29.reader-token-EXAMPLE")
    end

    it "waits for a first dump, and names an overdue dump, a stopped timer and a failed run as problems" do
      host(pg_dump)
      play("OP_WORKS_BACKUPS", { "units" => units, "succeeded" => [] })
      expect(check.summary).to eq("No backup yet (pg_dump).")
      expect(BackupCheck.last.state).to eq("waiting")

      objects("weekly", [ { name: "pgdump/weekly/shadetree/shadetree_production/20261201T020001Z.dump.age", size: "1", updated: "2026-12-01T02:00:05Z" } ])
      stopped = "Id=op-works-backup.timer\nActiveState=inactive\nResult=success\n\nId=op-works-backup.service\nActiveState=failed\nResult=exit-code"
      play("OP_WORKS_BACKUPS", { "units" => stopped, "succeeded" => [] })
      check
      expect(BackupCheck.last).to have_attributes(state: "problem", problems: [
        "op-works-backup.timer isn't running: no backups are being taken.", "The last op-works-backup.service run failed (exit-code).",
        "shadetree_production's newest dump is from 2026-12-01 02:00:05 UTC: overdue for a daily backup."
      ])
    end

    # LOCAL-TIME: against the last run that was due, not a day later by its age alone.
    describe "a missed night" do
      def newest(updated) = objects("daily", [ { name: "pgdump/daily/shadetree/shadetree_production/x.dump.age", size: "1", updated: updated.iso8601 } ])

      def state(units: self.units, **vars)
        host(pg_dump.merge(vars.transform_keys { "backup_agent_#{_1}" }))
        play("OP_WORKS_BACKUPS", { "units" => units, "succeeded" => [] })
        check
        BackupCheck.last.state
      end

      it "is overdue two hours after its run was due, in UTC or a zone, however young the backup before" do
        newest(Time.utc(2026, 12, 6, 4, 13)) # 25 h 57 min old
        expect([ state(at: "04:09"), state(at: "04:11"), state(at: "23:10", zone: "America/New_York"), state(at: "23:12", zone: "America/New_York") ]).to eq(%w[problem ok problem ok])
        newest(Time.utc(2026, 12, 7, 4, 9, 30))
        expect(state(at: "04:09")).to eq("ok")
      end

      it "is overdue by its age as before where the last run was due by another schedule, or still goes on" do
        newest(Time.utc(2026, 12, 6, 4, 11))
        going = units.sub("ActiveState=inactive", "ActiveState=activating")
        expect(state(at: "03:30", units: going)).to eq("ok")
        change = ChangeRequest.new(root: "legacy/shadetree", kind: "services", title: "x", state: "failed", files: [], target_path: Generated::ServicesFile.path_for("legacy/shadetree", "shadetree"), **ChangeRequest.requested_by(operator))
        change.save!(validate: false)
        expect(state(at: "03:30")).to eq("problem") # it never reached main
        change.update_columns(merge_sha: "c" * 40)
        expect(state(at: "03:30")).to eq("ok")
        newest(Time.utc(2026, 12, 6, 4, 9)) # 26 h 1 min
        expect([ state(at: "03:30"), state(at: "03:30", units: going), state(at: "03:30", zone: "America/New_York") ]).to eq(%w[problem problem ok])
      end
    end

    it "reads pgBackRest's backups, its restorable window and WAL archiving's state" do
      host(pgbackrest)
      report = { "units" => units, "stanza_status" => 0, "archive_max" => "00000001000000000000002A",
                 "backups" => [ [ now.to_i - 86_400, "full", 9_000, false ], [ now.to_i - 3_600, "diff", 100, false ] ],
                 "oldest_stop" => now.to_i - 604_800, "archiver" => [ "on", (now.to_i - 30).to_s, "0", "0", now.to_i.to_s ] }
      play("OP_WORKS_BACKUPS", report)
      check
      expect(BackupCheck.last).to have_attributes(state: "ok", last_backup_at: now - 1.hour)
      expect(BackupCheck.last.details).to include("oldest_ended" => (now - 7.days).iso8601, "last_archived_at" => (now - 30.seconds).iso8601)

      play("OP_WORKS_BACKUPS", report.merge("stanza_status" => 1, "backups" => [ [ now.to_i - 200_000, "diff", 1, true ] ],
                                            "archiver" => [ "off", "100", "200", "3", now.to_i.to_s ]))
      check
      expect(BackupCheck.last.problems).to eq([
        "pgBackRest reports its stanza with code 1: run pgbackrest info on the instance.",
        "The newest pgBackRest backup, from 2026-12-04 22:36:40 UTC, ended in an error.",
        "The newest pgBackRest backup is from 2026-12-04 22:36:40 UTC: overdue.",
        "WAL archiving is \"off\", not on: no point-in-time restore past the last backup.",
        "WAL archiving has failed since 1970-01-01 00:03:20 UTC."
      ])
    end

    it "waits on a fresh stanza, and names an unreadable repository or archiver, and archiving that fell behind (R158-6, 7, 11)" do
      host(pgbackrest)
      play("OP_WORKS_BACKUPS", { "units" => units, "stanza_status" => 2, "backups" => [], "archiver" => [ "on", "0", "0", "0", now.to_i.to_s, "", "000000010000000000000001" ] })
      check
      expect(BackupCheck.last).to have_attributes(state: "waiting", problems: [])

      play("OP_WORKS_BACKUPS", { "units" => units, "backups" => [], "archiver" => [], "errors" => { "info" => "ERROR: [039]: HTTP request failed", "archiver" => "psql: connection refused" } })
      check
      expect(BackupCheck.last.problems).to eq([ "pgBackRest couldn't read its repository: ERROR: [039]: HTTP request failed", "WAL archiving's state couldn't be read: psql: connection refused" ])

      behind = [ "on", (now.to_i - 7_200).to_s, "0", "0", now.to_i.to_s, "0000000100000000000000FE", "000000010000000100000002" ]
      play("OP_WORKS_BACKUPS", { "units" => units, "backups" => [ [ now.to_i - 3_600, "diff", 1, false ] ], "archiver" => behind })
      check
      expect(BackupCheck.last.problems).to eq([ "WAL archiving is behind: the last segment archived was 0000000100000000000000FE, 2.0 hours ago, and 000000010000000100000002 is current." ])
      play("OP_WORKS_BACKUPS", { "units" => units, "backups" => [ [ now.to_i - 3_600, "diff", 1, false ] ], "archiver" => behind.first(5) + [ "0000000100000000000000FF", "000000010000000100000000" ] })
      check
      expect(BackupCheck.last.state).to eq("ok") # one segment on, still being written
    end

    it "records nothing for a run that was cancelled (R158-8)" do
      host(pg_dump)
      allow_any_instance_of(described_class).to receive(:backup_inputs!).and_raise(Runs::Ended)
      expect { check }.not_to change(BackupCheck, :count)
    end

    it "records a failed check when the host has no policy, the play fails or reports nothing usable, or the bucket can't be read" do
      host({})
      play("OP_WORKS_BACKUPS", { "units" => units })
      expect(lines(check).last).to eq("Failed: shadetree has no backup policy on main")
      host(pgbackrest)
      play("OP_WORKS_BACKUPS", { "units" => units }, recap: "ok=1 changed=0 unreachable=1 failed=0")
      expect(lines(check).last).to eq("Failed: The backup check didn't finish: 1 unreachable, 0 failed.")
      play("OP_WORKS_BACKUPS", "nothing")
      expect(lines(check).last).to eq("Failed: The play reported nothing.")
      [ "OP_WORKS_BACKUPS [1]", "OP_WORKS_BACKUPS {" ].each do |bad|
        play("OP_WORKS_BACKUPS", bad)
        expect(lines(check).last).to eq("Failed: The play's report isn't the shape backups.yml prints.")
      end
      fake.join("out").write("ok: [h] => {\n    \"msg\": \"OP_WORKS_BACKUPS {\n}\nPLAY RECAP ****\nshadetree-vm.hostilecity.net : ok=1 changed=0 unreachable=0 failed=0\n")
      expect(lines(check).last).to eq("Failed: A line the play printed isn't the shape it prints.")
      host(pg_dump)
      play("OP_WORKS_BACKUPS", { "units" => units })
      stub_request(:get, api).with(query: hash_including("prefix" => "pgdump/daily/shadetree/shadetree_production/")).to_return(json({}, status: 403))
      expect(lines(check).last).to eq("Failed: the Backup bucket couldn't be read: listing pgdump/daily/shadetree/shadetree_production/ gave HTTP 403")
      expect(BackupCheck.where(state: "failed").count).to eq(7)
    end

    it "refuses without the Backup bucket, or when its keys can't be opened or used" do
      host(pg_dump)
      play("OP_WORKS_BACKUPS", { "units" => units })
      Integration.for("backup_bucket").update_columns(credential_box: "garbage")
      expect(lines(check).last).to eq("Failed: the Backup bucket's keys can't be opened by this worker: save them again in Settings, Integrations")
      save("backup_bucket", { bucket: "op-works-backups" }, BackupBundle.credential)
      allow(Integrations::BackupBucket).to receive(:parse).and_raise(Integrations::BackupBucket::Unreadable, "is broken")
      expect(lines(check).last).to eq("Failed: the Backup bucket can't be used: is broken")
      Integration.for("backup_bucket").destroy!
      expect(lines(check).last).to eq("Failed: the Backup bucket isn't set up in Settings, Integrations")
    end
  end

  describe Runs::RestoreTestJob do
    def test_restore = run!("restore_test", described_class)

    let(:counts) { { "shadetree_production" => [ 12, { "jobs" => 412_880, "customers" => 18_204 } ] } }

    it "restores pgBackRest's newest backup on the VM and records the counts, naming a chosen table it didn't find" do
      host(pgbackrest.merge("backup_agent_restore_tables" => %w[jobs customers invoices]))
      play("OP_WORKS_RESTORE_TEST", counts)
      run = test_restore
      expect(run).to have_attributes(state: "succeeded", summary: "Restored 1 database (pgbackrest): shadetree_production, 12 tables, jobs 412880 rows, customers 18204 rows. Not found in any database: invoices.")
      expect(BackupCheck.sole).to have_attributes(kind: "restore_test", state: "ok", details: counts)
      expect(calls.last["args"]).to include("restore_test.yml")
      expect(calls.last["dumps"]).to be_nil
    end

    it "downloads and decrypts pg_dump's newest dump of each database for the VM, and leaves no copy behind" do
      host(pg_dump)
      play("OP_WORKS_RESTORE_TEST", counts)
      name = "pgdump/monthly/shadetree/shadetree_production/20261201T020001Z.dump.age"
      objects("monthly", [ { name:, size: "10", updated: "2026-12-01T02:00:05Z" } ])
      recipient = Integrations::BackupBucket.recipient(BackupBundle.identity)
      encrypted, = Open3.capture2("age", "--recipient", recipient, stdin_data: "PGDMP the dump", binmode: true)
      stub_request(:get, "#{api}/#{ERB::Util.url_encode(name)}?alt=media").to_return(status: 200, body: encrypted)
      run = test_restore
      expect(run.state).to eq("succeeded")
      expect(calls.last["dumps"]).to eq("shadetree_production.dump" => "PGDMP the dump")
      expect(workspaces.join("runs").children).to be_empty
    end

    it "fails, and records it, without a dump to test, when a download is refused, or the play fails or reports badly" do
      host(pg_dump)
      play("OP_WORKS_RESTORE_TEST", counts)
      expect(lines(test_restore).last).to eq("Failed: no dump in the bucket for shadetree_production")
      name = "pgdump/daily/shadetree/shadetree_production/20261207T020001Z.dump.age"
      objects("daily", [ { name:, size: "10", updated: "2026-12-07T02:00:05Z" } ])
      stub_request(:get, "#{api}/#{ERB::Util.url_encode(name)}?alt=media").to_return(status: 403, body: "{}")
      expect(lines(test_restore).last).to eq("Failed: the Backup bucket couldn't be read: downloading #{name} gave HTTP 403")
      host(pgbackrest)
      play("OP_WORKS_RESTORE_TEST", counts, recap: "ok=3 changed=1 unreachable=0 failed=1")
      expect(lines(test_restore).last).to eq("Failed: The restore test didn't finish: 0 unreachable, 1 failed.")
      play("OP_WORKS_RESTORE_TEST", "nothing")
      expect(lines(test_restore).last).to eq("Failed: The play reported no counts.")
      [ "OP_WORKS_RESTORE_TEST {\"a\": [1]}", "OP_WORKS_RESTORE_TEST nope" ].each do |bad|
        play("OP_WORKS_RESTORE_TEST", bad)
        expect(lines(test_restore).last).to eq("Failed: The play's report isn't the shape restore_test.yml prints.")
      end
      expect(BackupCheck.where(kind: "restore_test", state: "failed").order(:id).pluck(:summary).first).to eq("No dump in the bucket for shadetree_production")
      allow_any_instance_of(described_class).to receive(:backup_inputs!).and_raise(ArgumentError)
      test_restore
      expect(BackupCheck.last.summary).to eq("The restore test stopped on an error.")
      allow_any_instance_of(described_class).to receive(:backup_inputs!).and_raise(Runs::Ended)
      expect { test_restore }.not_to change(BackupCheck, :count) # a cancelled test isn't a failed one
    end
  end

  describe Runs::RestoreJob do
    def restore(**parameters)
      run = Runs.start!(job_type: "restore", parameters: { tenant: "legacy/shadetree", instance: "shadetree", database: "shadetree_production", into: "shadetree_restored" }.merge(parameters), actor: operator)
      described_class.perform_now(run.id)
      run.reload
    end

    it "restores pgBackRest to a chosen time into a new database, telling the play what and where, and refuses a time past the archive" do
      host(pgbackrest.merge("postgres_app_user" => "shadetree"))
      BackupCheck.create!(tenant: "legacy/shadetree", name: "shadetree", kind: "status", state: "ok", checked_at: now, details: { "last_archived_at" => "2026-12-07T06:00:00Z" })
      expect(lines(restore(time: "2026-12-07 06:05:00")).last).to eq("Failed: 2026-12-07 06:05:00 UTC is after the newest archived WAL (2026-12-07 06:00:00 UTC, at the last backup check): choose an earlier time, or check backups first")
      fake.join("out").write("PLAY RECAP ****\nshadetree-vm.hostilecity.net : ok=9 changed=4 unreachable=0 failed=0\n")
      run = restore(time: "2026-12-07 05:50:00")
      expect(run).to have_attributes(state: "succeeded", summary: "Restored shadetree_production into shadetree_restored on shadetree as at 2026-12-07 05:50:00 UTC. Check it, then point the app at it or copy what you need.")
      expect(calls.last["args"]).to include("restore.yml")
      expect(calls.last["restore"]).to eq("OP_WORKS_RESTORE_DATABASE" => "shadetree_production", "OP_WORKS_RESTORE_INTO" => "shadetree_restored", "OP_WORKS_RESTORE_TIME" => "2026-12-07 05:50:00",
                                          "OP_WORKS_RESTORE_MODE" => "new", "OP_WORKS_RESTORE_KEEP" => "")
    end

    it "says that no backup is from before the time, or that they couldn't be listed, for a new database and for Replace" do
      host(pgbackrest.merge("postgres_app_user" => "shadetree"))
      { "OP_WORKS_RESTORE_NO_BACKUP" => "There is no backup from before 2026-12-07 05:50:00 UTC.", "OP_WORKS_RESTORE_UNLISTED" => "pgBackRest's list of backups couldn't be read." }.each do |marker, words|
        play(marker, marker, recap: "ok=2 changed=0 unreachable=0 failed=1")
        [ {}, { into: nil, mode: "replace" } ].each do |more|
          run = restore(time: "2026-12-07 05:50:00", **more)
          expect([ run.state, lines(run).last ]).to eq([ "failed", "Failed: #{words} Nothing was made or changed." ])
        end
      end
    end

    it "fetches and decrypts pg_dump's newest dump for the play, and refuses a point in time for pg_dump" do
      host(pg_dump)
      fake.join("out").write("PLAY RECAP ****\nshadetree-vm.hostilecity.net : ok=9 changed=4 unreachable=0 failed=0\n")
      name = "pgdump/daily/shadetree/shadetree_production/20261207T020001Z.dump.age"
      objects("daily", [ { name:, size: "10", updated: "2026-12-07T02:00:05Z" } ])
      encrypted, = Open3.capture2("age", "--recipient", Integrations::BackupBucket.recipient(BackupBundle.identity), stdin_data: "PGDMP", binmode: true)
      stub_request(:get, "#{api}/#{ERB::Util.url_encode(name)}?alt=media").to_return(status: 200, body: encrypted)
      run = restore
      expect(run.summary).to start_with("Restored shadetree_production into shadetree_restored on shadetree from its newest backup.")
      expect(calls.last["dumps"]).to eq("shadetree_production.dump" => "PGDMP")
      expect(lines(restore(time: "2026-12-07 05:50:00")).last).to eq("Failed: a point-in-time restore needs pgBackRest; shadetree backs up with pg_dump")
      fake.join("out").write("PLAY RECAP ****\nshadetree-vm.hostilecity.net : ok=3 changed=1 unreachable=0 failed=1\n")
      expect(lines(restore).last).to eq("Failed: The restore didn't finish: 0 unreachable, 1 failed. If shadetree_restored was made on shadetree, drop it by hand (docs/runbooks/console-setup.md).")
      play("OP_WORKS_RESTORE_DROPPED", "OP_WORKS_RESTORE_DROPPED", recap: "ok=3 changed=1 unreachable=0 failed=1")
      expect(lines(restore).last).to eq("Failed: The restore didn't finish: 0 unreachable, 1 failed; the new database shadetree_restored was dropped.")
      play("OP_WORKS_RESTORE_EXISTS", "OP_WORKS_RESTORE_EXISTS", recap: "ok=1 changed=0 unreachable=0 failed=1")
      expect(lines(restore(into: "shadetree_copy")).last).to eq("Failed: A database named shadetree_copy exists on shadetree: choose another name. Nothing was made or changed.")
      expect(lines(restore(database: "other_db")).last).to eq("Failed: other_db isn't one of shadetree's backed-up databases (shadetree_production)")
    end

    it "refuses a restore over the database itself, a bad name, or a time that isn't a past UTC time, before anything runs" do
      base = { tenant: "legacy/shadetree", instance: "shadetree", database: "shadetree_production" }
      { { into: "shadetree_production" } => { "into" => "must differ from the database restored" },
        { into: "Bad-Name" } => { "into" => "must be lowercase letters, digits and _, starting with a letter or _" },
        { into: "x", time: "yesterday" } => { "time" => "must be a UTC time as YYYY-MM-DD HH:MM:SS" },
        { into: "x", time: "2026-13-45 99:00:00" } => { "time" => "must be a UTC time as YYYY-MM-DD HH:MM:SS" },
        { into: "x", time: "2026-02-30 00:00:00" } => { "time" => "must be a UTC time as YYYY-MM-DD HH:MM:SS" },
        { into: "x", time: "0000-01-01 00:00:00" } => { "time" => "must be a UTC time as YYYY-MM-DD HH:MM:SS" },
        { into: "x", time: "2027-01-01 00:00:00" } => { "time" => "must be in the past" } }.each do |more, errors|
        expect { Runs.start!(job_type: "restore", parameters: base.merge(more), actor: operator) }.to raise_error(Runs::Refused) { expect(_1.errors).to eq(errors) }
      end
    end
  end
end

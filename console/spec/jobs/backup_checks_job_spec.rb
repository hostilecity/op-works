require "rails_helper"

# Backups are checked daily and restore-tested weekly (P5-RUNS, AC-5.3): every current instance with a policy on main.
RSpec.describe BackupChecksJob do
  let(:operator) { create(:operator) }

  def services(name, services) = InstanceService.create!(tenant: "legacy/fleet", name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current, created_at: 1.month.ago)

  def instance(name) = Instance.create!(tenant: "legacy/fleet", name:, address: "module.#{name}", in_git: true, in_state: true)

  before { travel_to(Time.utc(2026, 12, 21, 6, 10)) }

  it "checks, or restore-tests, each current instance with backup_agent, once both integrations are set up; on schedule in production" do
    instance("fleet")
    instance("bare")
    services("fleet", { "postgres" => {}, "backup_agent" => { "method" => "pg_dump" } })
    services("bare", { "docker" => {} })
    services("gone", { "backup_agent" => {} })
    expect { described_class.perform_now }.not_to change(Run, :count)

    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }
    Integration.transaction { Integration.for("backup_bucket").change!(settings: { bucket: "op-works-backups" }, secret: BackupBundle.credential, actor: operator) }
    expect { described_class.perform_now }.to change(Run, :count).by(1)
    expect { RestoreTestsJob.perform_now }.to change(Run, :count).by(1)
    expect(Run.order(:id).last(2).map { [ _1.job_type, _1.parameters, _1.started_by_type ] }).to eq([ [ "backup_check", { "tenant" => "legacy/fleet", "instance" => "fleet" }, "system" ],
                                                                                                      [ "restore_test", { "tenant" => "legacy/fleet", "instance" => "fleet" }, "system" ] ])
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production")
    expect(schedule.values_at("check_backups", "test_restores")).to eq([ { "class" => "BackupChecksJob", "schedule" => "10 * * * * Etc/UTC" },
                                                                         { "class" => "RestoreTestsJob", "schedule" => "40 6 * * 1 Etc/UTC" } ])
  end

  # LOCAL-TIME: whatever its time, a missed run is looked for once it should have ended, and never later than the daily check.
  describe "when a check is due" do
    let(:midnight) { Time.utc(2026, 12, 22) }
    let(:policy) { { "method" => "pg_dump", "interval" => "daily", "at" => "03:30" } }

    before do
      allow_any_instance_of(Integration).to receive(:set_up?).and_return(true)
      instance("fleet")
    end

    # The hours of a day at which a check starts, each recorded as it ends.
    def checks(checked: midnight - 1.hour)
      BackupCheck.create!(tenant: "legacy/fleet", name: "fleet", kind: "status", state: "ok", checked_at: checked) if checked
      (0..23).select do |hour|
        travel_to(midnight + hour.hours + 10.minutes)
        started = false
        allow(Runs).to receive(:check_backups!) { started = true }
        described_class.perform_now
        BackupCheck.create!(tenant: "legacy/fleet", name: "fleet", kind: "status", state: "ok", checked_at: Time.current) if started
        started
      end
    end

    it "is at 06:10 UTC, and after the run where that is another time" do
      row = services("fleet", { "backup_agent" => policy })
      expect(checks).to eq([ 6 ]) # due 03:30, and two hours for it
      BackupCheck.delete_all
      row.update!(services: { "backup_agent" => policy.merge("at" => "02:00", "zone" => "America/New_York") })
      expect(checks).to eq([ 6, 9 ]) # 07:00 UTC
      BackupCheck.delete_all
      row.update!(services: { "backup_agent" => policy.merge("interval" => "weekly", "at" => "12:00") })
      expect(checks).to eq([ 6 ]) # a Tuesday
    end

    it "is the daily one alone for a policy changed since its run, and for one never checked waits until its instance has it" do
      services("fleet", { "backup_agent" => policy.merge("at" => "12:00") })
      path = Generated::ServicesFile.path_for("legacy/fleet", "fleet")
      ChangeRequest.new(root: "legacy/fleet", kind: "services", title: "x", state: "applied", files: [], target_path: path, updated_at: midnight + 13.hours, **ChangeRequest.requested_by(operator)).save!(validate: false)
      expect(checks).to eq([ 6 ])

      BackupCheck.delete_all
      expect(checks(checked: nil)).to eq([]) # its first run is due tomorrow
      BackupCheck.delete_all
      change = ChangeRequest.last
      change.update_columns(updated_at: midnight - 1.day)
      expect(checks(checked: nil)).to eq([ 0, 6, 14 ])
      BackupCheck.delete_all
      change.update_columns(state: "failed", merge_sha: "c" * 40)
      expect(checks(checked: nil)).to eq([])
    end

    # One that couldn't begin (no credential, a stopped worker) records nothing.
    it "isn't tried again every hour when it couldn't begin" do
      services("fleet", { "backup_agent" => policy })
      travel_to(midnight + 6.hours + 10.minutes)
      expect { described_class.perform_now }.to change(Run, :count).by(1)
      Run.last.update_columns(state: "failed", failure_reason: "error", finished_at: Time.current)
      travel_to(midnight + 7.hours + 10.minutes)
      expect { described_class.perform_now }.not_to change(Run, :count)
      travel_to(midnight + 30.hours + 10.minutes)
      expect { described_class.perform_now }.to change(Run, :count).by(1)
    end

    describe "after the instance started" do
      let(:at) { midnight + 5.hours }

      def ran(job_type, parameters, **facts)
        Run.create!(job_type:, root: "legacy/fleet", parameters:, state: "succeeded", created_at: at, started_at: at, finished_at: at, **facts, **Run.starter_columns(operator))
      end

      def changed(kind, name: "fleet", **values)
        change = ChangeRequest.new(root: "legacy/fleet", kind:, title: "x", state: "applied", files: [], target_path: Generated::Writer.path_for("legacy/fleet", name), updated_at: at, touched_at: at, **values, **ChangeRequest.requested_by(operator))
        change.save!(validate: false)
        ran("apply", { "change_request" => change.id })
      end

      before { services("fleet", { "backup_agent" => policy }) }

      { "Start" => -> { ran("power", { "instance" => "fleet", "turn" => "on" }, power: { "asked_at" => at.iso8601 }) },
        "a reboot" => -> { ran("reboot", { "instance" => "fleet" }, reboot: { "asked_at" => at.iso8601 }) },
        "a change that turned it on and stops it again" => -> { ran("power", { "instance" => "fleet", "turn" => "off", "change_request" => 1 }) },
        "a rebuild" => -> { changed("rebuild") },
        "a change that turned it off and on" => -> { changed("resize", needs_power_off: true) },
        "a change of another's that did" => -> { changed("put_back", name: "web", plan_hash: "a" * 64, plan_summary: { "plan_hash" => "a" * 64, "power_off" => %w[fleet] }) } }.each do |what, start|
        it "waits two hours after #{what}, then is made up for" do
          instance_exec(&start)
          expect(checks).to eq([ 7 ])
        end
      end

      it "doesn't wait for a stop, a look, a press that asked nothing or a change that left it on" do
        ran("power", { "instance" => "fleet", "turn" => "off" }, power: { "asked_at" => at.iso8601 })
        ran("reboot", { "instance" => "fleet", "look_only" => true }, reboot: { "asked_at" => at.iso8601 })
        ran("reboot", { "instance" => "fleet" }, reboot: { "outcome" => "not_rebooted" })
        changed("access")
        changed("resize", needs_power_off: true, state: "failed", touched_at: nil) # refused before its merge
        expect(checks).to eq([ 6 ])
      end

      it "looks again two hours later at a backup it had found overdue, once" do
        row = InstanceService.sole
        row.update!(created_at: midnight - 1.month)
        BackupCheck.create!(tenant: "legacy/fleet", name: "fleet", kind: "status", state: "problem", problems: [ "The newest pgBackRest backup is from 2026-12-21 03:31:00 UTC: overdue." ], checked_at: midnight + 6.hours + 11.minutes)
        ran("reboot", { "instance" => "fleet" }, reboot: { "asked_at" => at.iso8601 }, started_at: midnight + 6.hours + 20.minutes, finished_at: midnight + 6.hours + 22.minutes)
        expect(checks(checked: nil)).to eq([ 9 ])
      end

      it "waits while a change still owes it a stop" do
        Instance.sole.update!(stop_owed_for: 1)
        expect(checks).to eq([])
      end

      it "holds back the first check of a policy too, whenever it ended" do
        ran("reboot", { "instance" => "fleet" }, reboot: { "asked_at" => at.iso8601 }, finished_at: midnight + 6.5.hours)
        expect(checks(checked: nil)).to eq([ 9 ])
      end
    end

    it "looks at a new policy first after its first run, or at the next 06:10, whichever comes first" do
      row = services("fleet", { "backup_agent" => policy.merge("at" => "16:00") })
      row.update!(created_at: midnight + 14.hours)
      expect(checks(checked: nil)).to eq([ 18 ])
      BackupCheck.delete_all
      row.update!(services: { "backup_agent" => policy })
      expect(checks(checked: nil)).to eq([]) # 03:30 the next night
      row.update!(created_at: midnight - 10.hours)
      expect(checks(checked: nil).first).to eq(6)
    end
  end
end

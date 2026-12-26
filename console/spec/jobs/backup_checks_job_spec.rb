require "rails_helper"

# Backups are checked daily and restore-tested weekly (P5-RUNS, AC-5.3): every current instance with a policy on main.
RSpec.describe BackupChecksJob do
  let(:operator) { create(:operator) }

  def services(name, services) = InstanceService.create!(tenant: "legacy/fleet", name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)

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

    it "is the daily one alone for a policy never checked, or changed since its run" do
      services("fleet", { "backup_agent" => policy.merge("at" => "12:00") })
      travel_to(midnight + 15.hours)
      allow(Runs).to receive(:check_backups!)
      described_class.perform_now
      expect(Runs).not_to have_received(:check_backups!)

      path = Generated::ServicesFile.path_for("legacy/fleet", "fleet")
      ChangeRequest.new(root: "legacy/fleet", kind: "services", title: "x", state: "applied", files: [], target_path: path, updated_at: midnight + 13.hours, **ChangeRequest.requested_by(operator)).save!(validate: false)
      expect(checks).to eq([ 6 ])
    end
  end
end

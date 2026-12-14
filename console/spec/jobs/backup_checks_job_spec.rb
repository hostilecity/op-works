require "rails_helper"

# Backups are checked daily and restore-tested weekly (P5-RUNS, AC-5.3): every current instance with a policy on main.
RSpec.describe BackupChecksJob do
  let(:operator) { create(:operator) }

  def services(name, services) = InstanceService.create!(tenant: "legacy/fleet", name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)

  def instance(name) = Instance.create!(tenant: "legacy/fleet", name:, address: "module.#{name}", in_git: true, in_state: true)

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
    expect(schedule.values_at("check_backups", "test_restores")).to eq([ { "class" => "BackupChecksJob", "schedule" => "10 6 * * * Etc/UTC" },
                                                                         { "class" => "RestoreTestsJob", "schedule" => "40 6 * * 1 Etc/UTC" } ])
  end
end

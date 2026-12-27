require "rails_helper"

# While an instance is stopped from the console (INSTANCE-POWER) no scheduled check asks it anything, and one that ran all the
# same records nothing: what was known before it stopped stands, and nobody is mailed for it. One off in any other way is
# checked as ever.
RSpec.describe "Scheduled checks of a stopped instance" do # rubocop:disable RSpec/DescribeClass -- seven jobs' one rule
  let(:operator) { create(:operator) }
  let!(:web) { made!("web-1", power_state: "off", stopped_at: 1.day.ago) }

  def made!(name, **)
    services = { "docker" => {}, "postgres" => {}, "backup_agent" => { "method" => "pg_dump" }, "github_runner" => {}, ServiceCatalog::TUNNEL => { "routes" => [] } }
    InstanceService.create!(tenant: "legacy/fleet", name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current, created_at: 1.month.ago)
    Instance.create!(tenant: "legacy/fleet", name:, address: "module.#{name}", in_git: true, in_state: true, **)
  end

  JOBS = [ ServiceChecksJob, BackupChecksJob, RestoreTestsJob, SizeChecksJob, PostgresReadsJob, DockerReadsJob, RunnerReadsJob, TunnelReadsJob ].freeze # rubocop:disable Lint/ConstantDefinitionInBlock, RSpec/LeakyConstantDeclaration

  before { allow(Integration).to receive(:for).and_wrap_original { |found, *args| found.call(*args).tap { |integration| allow(integration).to receive(:set_up?).and_return(true) } } }

  it "leaves it out of every one, and only it" do
    travel_to(Time.current.utc.change(hour: 6, min: 10)) # when backups are checked
    made!("db-1", power_state: "off") # off some other way
    made!("cache-1", power_state: "on", stopped_at: 1.minute.ago) # asked to stop, still on
    allow(Integrations::GithubApp).to receive(:integration).and_return(instance_double(Integration, set_up?: true))
    JOBS.each do |job|
      expect { job.perform_now }.to change(Run, :count).by(2)
      expect(Run.order(:id).last(2).map { _1.parameters["instance"] }).to match_array(%w[db-1 cache-1])
      Run.delete_all
    end
  end

  it "keeps what was found before it stopped, whatever a check finds since" do
    run = Run.create!(job_type: "backup_check", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "instance" => "web-1" }, **Run.starter_columns(operator))
    record = ->(model, **more) { Instance.record_check(model, tenant: "legacy/fleet", name: "web-1", run:, state: "failed", checked_at: Time.current, **more) }
    expect([ record.(ServiceCheck), record.(BackupCheck, kind: "status") ]).to eq([ nil, nil ])
    expect([ ServiceCheck.count, BackupCheck.count ]).to eq([ 0, 0 ])
    web.update!(stopped_at: nil)
    expect(record.(ServiceCheck)).to be_persisted
  end

  it "mails nothing of its disks: an alert raised before stays as it is" do
    mount = Digest::SHA256.hexdigest("/").first(16)
    %w[web-1 db-1].each { Alerts.raise!(key: "sizes.#{_1}.#{mount}", now: 2.days.ago, subject: "#{_1}: / fills by about 2027-01-10", body: "x") }
    Alerts::CheckJob.perform_now
    expect(Alert.open.pluck(:key)).to eq([ "sizes.web-1.#{mount}" ])
  end

  # LOCAL-TIME: no check runs while it is off, so an overdue backup found before would be said for as long as it is.
  it "clears an alert that is only of an overdue backup, and keeps one of anything else" do
    made!("db-1", power_state: "on")
    overdue = "shop's newest dump is from 2026-12-01 02:00:05 UTC: overdue for a daily backup."
    found = ->(name, *problems) { BackupCheck.create!(tenant: "legacy/fleet", name:, kind: "status", state: "problem", summary: "1 problem.", problems:, checked_at: 1.hour.ago) }
    alerts = lambda do
      Alerts::CheckJob.perform_now
      Alert.open.where("key LIKE 'backups.%'").order(:key).pluck(:key)
    end
    found.("web-1", overdue)
    found.("db-1", overdue)
    web.update!(power_state: "on", stopped_at: nil)
    expect(alerts.()).to eq(%w[backups.db-1 backups.web-1])
    web.update!(power_state: "off", stopped_at: Time.current)
    expect(alerts.()).to eq(%w[backups.db-1])
    web.update!(power_state: "on", stopped_at: nil)
    ran = ->(name, turn, **more) { Run.create!(job_type: "power", root: "legacy/fleet", parameters: { "instance" => name, "turn" => turn, **more }, power: { "asked_at" => Time.current.iso8601 }, state: "succeeded", started_at: Time.current, finished_at: Time.current, **Run.starter_columns(operator)) }
    ran.("web-1", "on")
    ran.("db-1", "off", "change_request" => 1)
    expect(alerts.()).to eq([]) # until the next check
    found.("web-1", overdue, "The last op-works-backup.service run failed (exit-code).")
    web.update!(power_state: "off", stopped_at: Time.current)
    expect(alerts.()).to eq(%w[backups.web-1])
  end
end

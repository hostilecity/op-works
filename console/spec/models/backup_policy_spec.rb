require "rails_helper"

# An instance's database backup policy (P5-POLICIES, FR-5.1): the backup_agent service's inputs, applied as a services
# change that keeps the file's other services.
RSpec.describe BackupPolicy do
  let(:operator) { create(:operator) }
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:instance) { Instance.create!(tenant: "legacy/shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true) }
  let(:postgres) { { "app_user" => "shadetree", "app_databases" => %w[shadetree_production shadetree_production_queue shadetree_production_cache shadetree_production_cable], "app_password" => { "secret" => "DB_PASSWORD" } } }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "a" * 40)
    ServiceSecret.put!(name: "DB_PASSWORD", value: "production-database-password", actor: operator)
    bucket!
  end

  def bucket! = Integration.transaction { Integration.for("backup_bucket").change!(settings: { bucket: "op-works-backups" }, secret: BackupBundle.credential, actor: operator) }

  def recorded(services) = InstanceService.create!(tenant: "legacy/shadetree", name: "shadetree", state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)

  def policy(**params) = described_class.new(instance:, params: params.presence)

  it "starts from main: none, with the app's own databases" do
    recorded("docker" => {}, "postgres" => postgres)
    expect(policy).to have_attributes(backup_method: "none", databases: "shadetree_production", interval: "daily", at: "02:00", applied: nil, refusal: nil)
    recorded_policy = { "method" => "pgbackrest", "databases" => %w[shadetree_production], "at" => "03:15", "keep_full" => 6 }
    InstanceService.last.update!(services: { "docker" => {}, "postgres" => postgres, "backup_agent" => recorded_policy })
    expect(policy).to have_attributes(backup_method: "pgbackrest", databases: "shadetree_production", at: "03:15", keep_full: "6", applied: recorded_policy)
  end

  # pgBackRest recreates PostgreSQL's container, which on the console's own instance is the worker's database: refused by what
  # the services would be, since main may have what was never applied.
  describe "on the console's own instance" do
    let(:kamal) { postgres.merge("kamal_network" => "kamal", "kamal_subnet" => "172.30.9.0/24") }

    before { allow(MoveRequest).to receive(:console_vm?).and_return(true) }

    def blocked = described_class::METHODS.select { policy.method_blocked?(_1) }

    def daily(at: "02:00") = policy(backup_method: "pg_dump", databases: "shadetree_production", interval: "daily", at:)

    it "takes a daily pg_dump, and changes to it, and never pgBackRest" do
      recorded("docker" => {}, "postgres" => kamal)
      expect(blocked).to eq(%w[pgbackrest])
      refused = policy(backup_method: "pgbackrest", databases: "shadetree_production", at: "02:00")
      expect(refused.submit!(actor: operator)).to be_nil
      expect(refused.errors.full_messages).to eq([ "shadetree runs this console: pgBackRest would restart the database it uses." ])
      change = daily.submit!(actor: operator)
      expect(change.files.sole.dig("services", "services", "backup_agent")).to include("method" => "pg_dump", "interval" => "daily")
      change.update!(state: "applied", merge_sha: "c" * 40)
      InstanceService.last.update!(services: change.files.sole.dig("services", "services"))
      expect(daily(at: "04:00")).to be_valid
      expect(policy(backup_method: "none")).to be_valid
    end

    it "changes nothing about pgBackRest that main has, which may never have been applied, but can take it out" do
      recorded("docker" => {}, "postgres" => kamal, "backup_agent" => { "method" => "pgbackrest", "databases" => %w[shadetree_production], "at" => "02:00" })
      expect(policy(backup_method: "pgbackrest", databases: "shadetree_production", at: "04:00")).not_to be_valid
      expect(blocked).to eq(%w[pg_dump pgbackrest])
      expect(policy(backup_method: "none")).to be_valid
    end

    it "doesn't go from pgBackRest to pg_dump by way of none, whatever says that it ran" do
      recorded("docker" => {}, "postgres" => kamal)
      expect(daily).to be_valid
      words = "shadetree runs this console: it may still have pgBackRest, and leaving that would restart the database it uses."
      check = BackupCheck.create!(tenant: "legacy/shadetree", name: "shadetree", kind: "status", state: "ok", backup_method: "pgbackrest", checked_at: Time.current, details: {})
      expect(daily.tap(&:valid?).errors.full_messages).to eq([ words ])
      check.destroy!
      expect(daily).to be_valid
      before = { "services" => { "name" => "shadetree", "services" => { "docker" => {}, "postgres" => kamal, "backup_agent" => { "method" => "pgbackrest", "databases" => %w[a], "at" => "02:00" } } } }
      change = ChangeRequest.create!(root: "legacy/shadetree", kind: "services", title: "x", state: "failed", files: [ before ], **ChangeRequest.requested_by(operator))
      expect(daily).to be_valid # it never reached main
      change.update_columns(merge_sha: "c" * 40, state: "applied")
      expect(daily.tap(&:valid?).errors.full_messages).to eq([ words ])
    end

    it "leaves every other instance alone" do
      allow(MoveRequest).to receive(:console_vm?).and_call_original
      recorded("docker" => {}, "postgres" => postgres, "backup_agent" => { "method" => "pgbackrest", "databases" => %w[shadetree_production], "at" => "02:00" })
      expect(blocked).to be_empty
      expect(daily).to be_valid
    end
  end

  it "applies pg_dump as a services change that keeps the other services" do
    recorded("docker" => {}, "postgres" => postgres)
    change = policy(backup_method: "pg_dump", databases: "shadetree_production", interval: "weekly", at: "02:30").submit!(actor: operator)
    expect(change).to have_attributes(kind: "services", title: "Backups on shadetree in shadetree (Legacy): pg_dump weekly at 02:30 UTC")
    services = change.files.sole.dig("services", "services")
    expect(services.keys).to eq(%w[docker postgres backup_agent])
    expect(services["backup_agent"]).to eq("method" => "pg_dump", "databases" => %w[shadetree_production], "at" => "02:30", "interval" => "weekly")
  end

  # LOCAL-TIME: main's schedule is in UTC until another zone is chosen, and one in UTC is written as it always was.
  it "keeps a schedule in UTC until it is given a zone, which the title names" do
    old = { "method" => "pg_dump", "databases" => %w[shadetree_production], "interval" => "daily", "at" => "02:00" }
    recorded("docker" => {}, "postgres" => postgres, "backup_agent" => old)
    expect(described_class.new(instance:)).to have_attributes(zone: "UTC")
    given = { backup_method: "pg_dump", databases: "shadetree_production", interval: "daily", at: "02:00" }
    expect(policy(**given, zone: "UTC").tap(&:valid?).errors.full_messages.to_sentence).to include("nothing to change")
    expect(policy(**given, zone: "New York").tap(&:valid?).errors.full_messages).to eq([ "Time zone isn't valid" ])
    expect(policy(**given, zone: "/").tap(&:valid?).errors.full_messages).to eq([ "Time zone isn't valid" ])
    change = policy(**given, zone: "America/New_York").submit!(actor: operator)
    expect(change.title).to end_with("pg_dump daily at 02:00 New York time")
    expect(change.files.sole.dig("services", "services", "backup_agent")).to eq(old.merge("zone" => "America/New_York"))
  end

  it "applies pgBackRest with a count kept, and none removes the service" do
    recorded("docker" => {}, "postgres" => postgres, "backup_agent" => { "method" => "pg_dump", "databases" => %w[shadetree_production], "interval" => "daily", "at" => "02:00" })
    change = policy(backup_method: "pgbackrest", databases: "shadetree_production", interval: "daily", at: "02:00", keep_full: "8").submit!(actor: operator)
    expect(change.title).to eq("Backups on shadetree in shadetree (Legacy): pgBackRest, full on Sundays at 02:00 UTC")
    expect(change.files.sole.dig("services", "services", "backup_agent")).to eq("method" => "pgbackrest", "databases" => %w[shadetree_production], "at" => "02:00", "keep_full" => 8)
    change.update!(state: "rejected")
    none = policy(backup_method: "none").submit!(actor: operator)
    expect(none.title).to eq("Backups on shadetree in shadetree (Legacy): none")
    expect(none.files.sole.dig("services", "services").keys).to eq(%w[docker postgres])
  end

  it "refuses an unknown method, inputs the catalog refuses, no change, and an instance without postgres" do
    recorded("docker" => {}, "postgres" => postgres)
    expect(policy(backup_method: "restic").tap(&:validate).errors.full_messages).to eq([ "Backup method must be pg_dump, pgBackRest or none" ])
    expect(policy(backup_method: "pg_dump", databases: "x", at: "25:00").tap(&:validate).errors.full_messages).to eq([ "At isn't valid" ])
    expect(policy(backup_method: "pgbackrest", databases: "x", keep_full: "lots").tap(&:validate).errors.full_messages).to eq([ "Full backups kept isn't valid" ])
    expect(policy(backup_method: "pg_dump", databases: " , ").tap(&:validate).errors.full_messages).to eq([ "Databases can't be empty: name at least one" ])
    expect(policy(backup_method: "none").submit!(actor: operator)).to be_nil
    expect(policy(backup_method: "none").tap(&:validate).errors.full_messages).to eq([ "These are the services main has already: nothing to change." ])
    InstanceService.last.update!(services: { "docker" => {} })
    expect(policy.refusal).to eq("Backups need the PostgreSQL service on shadetree: install it on the Services tab first.")
    expect(policy(backup_method: "pg_dump", databases: "x").submit!(actor: operator)).to be_nil
  end

  it "refuses a policy while the Backup bucket isn't set up, but lets none through (R156-2)" do
    recorded("docker" => {}, "postgres" => postgres, "backup_agent" => { "method" => "pg_dump", "databases" => %w[shadetree_production], "interval" => "daily", "at" => "02:00" })
    Integration.for("backup_bucket").destroy!
    expect(policy(backup_method: "pg_dump", databases: "shadetree_production").tap(&:validate).errors.full_messages).to eq([ "Set up the Backup bucket in Settings, Integrations first." ])
    expect(policy(backup_method: "none")).to be_valid
  end

  it "names each database once, and drops what the new method doesn't use" do
    recorded("docker" => {}, "postgres" => postgres, "backup_agent" => { "method" => "pgbackrest", "databases" => %w[shadetree_production], "at" => "02:00", "keep_full" => 8 })
    change = policy(backup_method: "pg_dump", databases: "shadetree_production, shadetree_production", interval: "monthly", at: "04:00", keep_full: "8").submit!(actor: operator)
    expect(change.files.sole.dig("services", "services", "backup_agent")).to eq("method" => "pg_dump", "databases" => %w[shadetree_production], "at" => "04:00", "interval" => "monthly")
  end

  it "says why nothing was opened when the check under the lock refuses (R156-1)" do
    recorded("docker" => {}, "postgres" => postgres)
    allow_any_instance_of(ServicesRequest).to receive(:submit!).and_wrap_original do |original, **args|
      original.receiver.errors.add(:base, "Change #9 for shadetree's services is still open.")
      nil
    end
    form = policy(backup_method: "pg_dump", databases: "shadetree_production")
    expect(form.submit!(actor: operator)).to be_nil
    expect(form.errors.full_messages).to eq([ "Change #9 for shadetree's services is still open." ])
  end

  it "describes what main has, even a backup_agent the form wouldn't write (R156-5)" do
    recorded("docker" => {}, "postgres" => postgres, "backup_agent" => nil)
    expect([ policy.applied?, policy.applied ]).to eq([ true, nil ])
    expect(described_class.describe("method" => "restic")).to eq("backup_agent with method \"restic\", which the console doesn't know")
    expect(described_class.describe("method" => "none")).to eq("none")
  end
end

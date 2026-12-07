require "rails_helper"

# An instance's database backup policy (P5-POLICIES, FR-5.1): the backup_agent service's inputs, applied as a services
# change that keeps the file's other services.
RSpec.describe BackupPolicy do
  let(:operator) { create(:operator) }
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:instance) { Instance.create!(project: "shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true) }
  let(:postgres) { { "app_user" => "shadetree", "app_databases" => %w[shadetree_production shadetree_production_queue shadetree_production_cache shadetree_production_cable], "app_password" => { "secret" => "DB_PASSWORD" } } }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "a" * 40)
    ServiceSecret.put!(name: "DB_PASSWORD", value: "production-database-password", actor: operator)
  end

  def recorded(services) = InstanceService.create!(project: "shadetree", name: "shadetree", state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)

  def policy(**params) = described_class.new(instance:, params: params.presence)

  it "starts from main: none, with the app's own databases" do
    recorded("docker" => {}, "postgres" => postgres)
    expect(policy).to have_attributes(backup_method: "none", databases: "shadetree_production", interval: "daily", at: "02:00", applied: nil, refusal: nil)
    recorded_policy = { "method" => "pgbackrest", "databases" => %w[shadetree_production], "at" => "03:15", "keep_full" => 6 }
    InstanceService.last.update!(services: { "docker" => {}, "postgres" => postgres, "backup_agent" => recorded_policy })
    expect(policy).to have_attributes(backup_method: "pgbackrest", databases: "shadetree_production", at: "03:15", keep_full: "6", applied: recorded_policy)
  end

  it "applies pg_dump as a services change that keeps the other services" do
    recorded("docker" => {}, "postgres" => postgres)
    change = policy(backup_method: "pg_dump", databases: "shadetree_production", interval: "weekly", at: "02:30").submit!(actor: operator)
    expect(change).to have_attributes(kind: "services", title: "Backups on shadetree (shadetree): pg_dump weekly at 02:30 UTC")
    services = change.files.sole.dig("services", "services")
    expect(services.keys).to eq(%w[docker postgres backup_agent])
    expect(services["backup_agent"]).to eq("method" => "pg_dump", "databases" => %w[shadetree_production], "at" => "02:30", "interval" => "weekly")
  end

  it "applies pgBackRest with a count kept, and none removes the service" do
    recorded("docker" => {}, "postgres" => postgres, "backup_agent" => { "method" => "pg_dump", "databases" => %w[shadetree_production], "interval" => "daily", "at" => "02:00" })
    change = policy(backup_method: "pgbackrest", databases: "shadetree_production", interval: "daily", at: "02:00", keep_full: "8").submit!(actor: operator)
    expect(change.title).to eq("Backups on shadetree (shadetree): pgBackRest, full on Sundays at 02:00 UTC")
    expect(change.files.sole.dig("services", "services", "backup_agent")).to eq("method" => "pgbackrest", "databases" => %w[shadetree_production], "at" => "02:00", "keep_full" => 8)
    change.update!(state: "rejected")
    none = policy(backup_method: "none").submit!(actor: operator)
    expect(none.title).to eq("Backups on shadetree (shadetree): none")
    expect(none.files.sole.dig("services", "services").keys).to eq(%w[docker postgres])
  end

  it "refuses an unknown method, inputs the catalog refuses, no change, and an instance without postgres" do
    recorded("docker" => {}, "postgres" => postgres)
    expect(policy(backup_method: "restic").tap(&:validate).errors.full_messages).to eq([ "Backup method must be pg_dump, pgBackRest or none" ])
    expect(policy(backup_method: "pg_dump", databases: "x", at: "25:00").tap(&:validate).errors.full_messages).to eq([ "Backup_agent.at isn't a valid time" ])
    expect(policy(backup_method: "pgbackrest", databases: "x", keep_full: "lots").tap(&:validate).errors.full_messages).to eq([ "Backup_agent.keep_full isn't a valid count" ])
    expect(policy(backup_method: "none").submit!(actor: operator)).to be_nil
    expect(policy(backup_method: "none").tap(&:validate).errors.full_messages).to eq([ "These are the services main has already: nothing to change." ])
    InstanceService.last.update!(services: { "docker" => {} })
    expect(policy.refusal).to eq("Backups need the PostgreSQL service on shadetree: add it under Change services first.")
    expect(policy(backup_method: "pg_dump", databases: "x").submit!(actor: operator)).to be_nil
  end
end

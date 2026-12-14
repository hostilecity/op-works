require "rails_helper"

# Change an instance's services (P4-INSTALL, FR-4.2, FR-4.3): checked against the recorded catalog, proposed as a change.
RSpec.describe ServicesRequest do
  let(:operator) { create(:operator) }
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:instance) { Instance.create!(tenant: "legacy/shadetree", name: "stg-shadetree", address: "module.stg-shadetree", in_git: true, in_state: true) }
  let(:postgres) { { "app_user" => "shadetree", "app_databases" => "shadetree_staging, shadetree_staging_cache", "app_password" => "STG_DB_PASSWORD" } }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "a" * 40)
    ServiceSecret.put!(name: "STG_DB_PASSWORD", value: "staging-database-password", actor: operator)
  end

  def form(selected: { "docker" => "1", "postgres" => "1" }, inputs: { "postgres" => postgres }) = described_class.new(instance:, selected:, inputs:)

  def recorded(state: "generated", services: {}) = InstanceService.create!(tenant: "legacy/shadetree", name: "stg-shadetree", state:, services:, commit_sha: "a" * 40, synced_at: Time.current)

  it "parses typed inputs by type, and proposes a services change with the services file" do
    request = form
    expect(request.services).to eq("docker" => {}, "postgres" => { "app_user" => "shadetree", "app_databases" => %w[shadetree_staging shadetree_staging_cache], "app_password" => { "secret" => "STG_DB_PASSWORD" } })
    expect([ request.shown("postgres", "app_databases"), request.shown("postgres", "app_password"), request.shown("postgres", "app_user") ]).to eq([ "shadetree_staging, shadetree_staging_cache", "STG_DB_PASSWORD", "shadetree" ])
    expect(request.offered.map(&:name)).to include("docker", "postgres")
    change = request.submit!(actor: operator)
    expect(change).to have_attributes(kind: "services", root: "legacy/shadetree", target_path: "tf-config/projects/shadetree/instance_stg-shadetree.services.yml",
                                      instance_name: "stg-shadetree", title: "Services on stg-shadetree in shadetree (Legacy): docker, postgres")
    rendered = change.file_operations.sole.last
    expect(rendered).to be_a(Generated::ServicesFile::Rendered)
    expect(rendered.content).to eq(Generated::ServicesFile.new(tenant: "legacy/shadetree", name: "stg-shadetree", services: request.services, catalog:).content)
    expect(rendered.declarations).to eq([])
    expect(Run.last).to have_attributes(job_type: "service_propose", parameters: { "tenant" => "legacy/shadetree", "change_request" => change.id })
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).last.changeset).to include("services" => [ [], %w[docker postgres] ])
  end

  it "parses the backup agent's choice, time and count inputs, keeping a count that isn't a number for the catalog to refuse (P5-AGENT)" do
    backup = { "method" => "pgbackrest", "databases" => "shadetree_staging", "interval" => "weekly", "at" => "02:30", "keep_full" => "6" }
    request = form(selected: { "docker" => "1", "postgres" => "1", "backup_agent" => "1" }, inputs: { "postgres" => postgres, "backup_agent" => backup })
    expect(request.services["backup_agent"]).to eq("method" => "pgbackrest", "databases" => [ "shadetree_staging" ], "interval" => "weekly", "at" => "02:30", "keep_full" => 6)
    expect(request).to be_valid
    bad = form(selected: { "docker" => "1", "postgres" => "1", "backup_agent" => "1" }, inputs: { "postgres" => postgres, "backup_agent" => backup.merge("keep_full" => "six") })
    expect(bad.services.dig("backup_agent", "keep_full")).to eq("six")
    expect(bad).not_to be_valid
    expect(bad.errors.full_messages).to include("Backup_agent.keep_full isn't a valid count")
  end

  it "starts from what main has, and refuses no change, a missing input, a missing dependency and a second open change" do
    recorded(services: { "docker" => {} })
    expect(described_class.new(instance:).services).to eq("docker" => {})
    expect(form(selected: { "docker" => "1" }, inputs: {}).submit!(actor: operator)).to be_nil
    expect(form(selected: { "docker" => "1" }, inputs: {}).tap(&:validate).errors.full_messages).to eq([ "These are the services main has already: nothing to change." ])
    expect(form(inputs: { "postgres" => postgres.except("app_user") }).tap(&:validate).errors.full_messages).to eq([ "Postgres.app_user is required" ])
    expect(form(selected: { "postgres" => "1" }).tap(&:validate).errors.full_messages).to eq([ "Postgres needs docker on the same instance" ])
    change = form.submit!(actor: operator)
    second = form
    expect(second.submit!(actor: operator)).to be_nil
    expect(second.errors.full_messages).to eq([ "Change ##{change.id} for stg-shadetree's services is still open." ])
  end

  it "keeps the rendered bytes when the catalog changes while the change is open (R152-2)" do
    change = form.submit!(actor: operator)
    StoredCatalog.update_all(entries: { "docker" => catalog.data["docker"].to_yaml })
    expect(change.reload.update(pr_number: 7)).to be(true)
    expect(change.paths).to eq([ "tf-config/projects/shadetree/instance_stg-shadetree.services.yml" ])
  end

  it "refuses secret names that aren't set, or that the worker's own settings use, and a pending change of the VM (R152-5, R152-7)" do
    expect(form(inputs: { "postgres" => postgres.merge("app_password" => "UNSET_SECRET") }).tap(&:validate).errors.full_messages)
      .to eq([ "UNSET_SECRET isn't set in Settings, Service secrets: set it first" ])
    expect(form(inputs: { "postgres" => postgres.merge("app_password" => "PATH") }).tap(&:validate).errors.full_messages)
      .to eq([ "PATH can't be a service secret's name: Ansible, ssh, git or Python reads it" ])
    expect(form(inputs: { "postgres" => "not a mapping" }).services["postgres"]).to eq({})
    instance.update!(address: "module.stg-shadetree")
    resize = ChangeRequest.create!(root: "legacy/shadetree", title: "Resize", kind: "resize", state: "waiting_for_approval",
                                   files: [ { "write" => { "name" => "stg-shadetree", "num_cpus" => 2, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "Hard disk 1" } } ],
                                   **ChangeRequest.requested_by(operator))
    expect(form.refusal).to eq("Change ##{resize.id} for stg-shadetree is still open: change its services once it is applied or ended.")
    resize.update!(state: "rejected") # a move is a change of the VM's own file too (ACCESS-SEGMENTS): services and backups wait for it
    move = ChangeRequest.create!(root: "legacy/shadetree", title: "Move", kind: "move", state: "failed", merge_sha: "d" * 40, merged_at: Time.current, failure: "no address",
                                 files: [ { "write" => { "name" => "stg-shadetree", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "Hard disk 1" } } ],
                                 **ChangeRequest.requested_by(operator))
    expect(form.refusal).to eq("Change ##{move.id} for stg-shadetree is still open: change its services once it is applied or ended.")
  end

  it "removes every service with an empty selection" do
    recorded(services: { "docker" => {} })
    change = form(selected: {}, inputs: {}).submit!(actor: operator)
    expect(change.title).to eq("Remove stg-shadetree's services in shadetree (Legacy)")
  end

  it "refuses while there is no catalog, the instance isn't created, or its file isn't the console's" do
    recorded(state: "edited")
    expect(form.refusal).to eq("tf-config/projects/shadetree/instance_stg-shadetree.services.yml isn't the console's, or was edited by hand: convert it in a pull request first.")
    expect(form.current).to eq({})
    instance.update!(in_state: false)
    expect(form.refusal).to eq("stg-shadetree isn't in git and created: change its services once main is applied.")
    StoredCatalog.delete_all
    expect(form.refusal).to start_with("Services can be changed once a plan has recorded the catalog")
    expect(form.offered).to eq([])
    StoredCatalog.create!(commit_sha: "a" * 40, entries: { "docker" => "name: other\n" }, synced_at: Time.current)
    expect(form.catalog).to be_nil
  end

  it "refuses a change whose files don't fit the catalog" do
    change = ChangeRequest.new(root: "legacy/shadetree", title: "x", kind: "services", files: [ { "services" => { "name" => "stg-shadetree", "services" => { "nope" => {} } } } ])
    expect(change).not_to be_valid
    expect(change.errors[:files]).to eq([ "don't fit the service catalog: nope isn't in the catalog" ])
    StoredCatalog.delete_all
    expect(change.tap(&:validate).errors[:files]).to eq([ "don't fit the service catalog: no catalog recorded yet: wait for a plan of a tenant's root" ])
    shaped = ChangeRequest.new(root: "legacy/shadetree", title: "x", kind: "services", files: [ { "agent_version" => "0.2.0" } ])
    expect(shaped.tap(&:validate).errors[:files]).to include("must be one services file for a services")
  end
end

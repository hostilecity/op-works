require "rails_helper"

# What main says about services, recorded from a plan's clone for the web app (P4-INSTALL, ADR 0009).
RSpec.describe Runs::ServicesSync do
  let(:repo) { Pathname(Dir.mktmpdir) }
  let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", **Run.starter_columns(Audit::SYSTEM)) }
  let(:log) { RunLog.new(run) }
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }

  before do
    FileUtils.cp_r(Rails.root.join("../ansible"), repo.join("ansible"))
    FileUtils.mkdir_p(repo.join("tf-config/projects/fleet"))
    generated = Generated::ServicesFile.new(tenant: "legacy/fleet", name: "fleet", services: { "docker" => {}, "postgres" => { "app_user" => "cmdb", "app_databases" => [ "cmdb_production" ], "app_password" => { "secret" => "CMDB_DB_PASSWORD" } } }, catalog:)
    repo.join(generated.path).write(generated.content)
    repo.join("tf-config/projects/fleet/instance_sandbox.services.yml").write("docker: {}\n") # not the console's
  end

  after { FileUtils.rm_rf(repo) }

  def sync(names = %w[fleet sandbox newbox]) = described_class.new(repo:, tenant: "legacy/fleet", names:, commit_sha: "c" * 40, log:).call

  it "records the catalog and each instance's services file: the console's, one it didn't write, or none" do
    InstanceService.create!(tenant: "legacy/fleet", name: "gone", state: "none", commit_sha: "a" * 40, synced_at: 1.day.ago)
    InstanceService.create!(tenant: "legacy/homealert", name: "security", state: "none", commit_sha: "a" * 40, synced_at: 1.day.ago)
    sync
    expect(StoredCatalog.latest).to have_attributes(commit_sha: "c" * 40)
    expect(StoredCatalog.catalog.entries.keys).to eq(catalog.entries.keys)
    rows = InstanceService.where(tenant: "legacy/fleet").order(:name).pluck(:name, :state, :services)
    expect(rows).to eq([ [ "fleet", "generated", { "docker" => {}, "postgres" => { "app_user" => "cmdb", "app_databases" => [ "cmdb_production" ], "app_password" => { "secret" => "CMDB_DB_PASSWORD" } } } ],
                         [ "newbox", "none", {} ], [ "sandbox", "edited", {} ] ])
    expect(InstanceService.find_by(name: "sandbox").problem).to eq("not a file the console generated, or edited since")
    expect(InstanceService.where(tenant: "legacy/homealert").count).to eq(1) # another project's are its own plan's
  end

  it "leaves everything as it was when main's catalog doesn't check, and says why" do
    sync
    repo.join("ansible/roles/docker/meta/console.yml").write("name: docker\n")
    expect { sync([ "fleet" ]) }.not_to(change { [ StoredCatalog.latest.attributes, InstanceService.count ] })
    expect(run.log_lines.pluck(:text).last).to start_with("The service catalog on main doesn't check, so services weren't recorded: docker:")
    repo.join("ansible/roles/docker/meta/console.yml").write("name: [unclosed\n")
    expect { sync([ "fleet" ]) }.not_to(change { StoredCatalog.latest.attributes })
    expect(run.log_lines.pluck(:text).last).to start_with("The service catalog on main doesn't check, so services weren't recorded: (")
  end
end

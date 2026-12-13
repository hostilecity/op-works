require "rails_helper"

# What the worker records about services for the web app (P4-INSTALL, ADR 0009), and the sealed service secrets
# (AC-4.3).
RSpec.describe "Services state" do
  let(:operator) { create(:operator) }
  let(:repo) { Rails.root.join("..") }
  let(:catalog) { ServiceCatalog.new(repo) }

  describe ServiceCatalog do
    it "checks a recorded catalog as it checks the repository's" do
      expect(described_class.from_data(catalog.data).entries.keys).to eq(catalog.entries.keys)
      expect { described_class.from_data([]) }.to raise_error(ServiceCatalog::Invalid, "the catalog must map roles to their entries")
      expect { described_class.from_data("docker" => { "name" => "docker" }) }.to raise_error(ServiceCatalog::Invalid, /installed_by/)
    end
  end

  describe StoredCatalog do
    it "keeps one row, the latest, and builds the catalog from it" do
      expect(described_class.catalog).to be_nil
      first = described_class.record!(catalog:, commit_sha: "a" * 40)
      second = described_class.record!(catalog:, commit_sha: "b" * 40)
      expect(described_class.count).to eq(1)
      expect([ first.id, described_class.latest.commit_sha ]).to eq([ second.id, "b" * 40 ])
      expect(described_class.catalog.entries.keys).to include("docker", "postgres")
      expect(described_class.new(commit_sha: "nope", entries: {}, synced_at: Time.current)).not_to be_valid
      expect { described_class.new(entries: { "docker" => "name: [unclosed" }).catalog }.to raise_error(ServiceCatalog::Invalid, /the recorded catalog isn't YAML/)
    end
  end

  describe InstanceService do
    let(:instance) { Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true) }

    it "names its file, its secret inputs' variables and its latest check" do
      row = described_class.create!(tenant: "legacy/fleet", name: "fleet", state: "generated", commit_sha: "a" * 40, synced_at: Time.current,
                                    services: { "docker" => {}, "postgres" => { "app_user" => "cmdb", "app_password" => { "secret" => "CMDB_DB" }, "x" => [ "a" ] } })
      expect(described_class.for(instance)).to eq(row)
      expect([ row.path, row.any?, row.secret_names ]).to eq([ "tf-config/projects/fleet/instance_fleet.services.yml", true, [ "CMDB_DB" ] ])
      run = Run.create!(job_type: "service_check", parameters: {}, root: "legacy/fleet", **Run.starter_columns(operator))
      old = ServiceCheck.create!(tenant: "legacy/fleet", name: "fleet", run:, state: "drifted", changed_tasks: 2, checked_at: 2.hours.ago)
      new = ServiceCheck.create!(tenant: "legacy/fleet", name: "fleet", run:, state: "in_sync", changed_tasks: 0, checked_at: 1.hour.ago)
      expect(ServiceCheck.latest_for(instance)).to eq(new)
      other = ServiceCheck.create!(tenant: "legacy/fleet", name: "sandbox", run:, state: "failed", checked_at: 3.hours.ago)
      expect(ServiceCheck.latest_by_instance(tenants: [ "legacy/fleet" ], names: %w[fleet sandbox])).to eq([ "legacy/fleet", "fleet" ] => new, [ "legacy/fleet", "sandbox" ] => other)
      expect(old).to be_persisted
      expect(described_class.new(tenant: "legacy/fleet", name: "x", state: "odd", commit_sha: "a" * 40, synced_at: Time.current)).not_to be_valid
    end
  end

  describe ServiceSecret do
    it "seals the value to the worker at once and audits by name only" do
      secret = described_class.put!(name: "SHADETREE_DB_PASSWORD", value: "correct horse battery", actor: operator)
      expect(secret.box).not_to include("correct horse")
      expect(secret.value).to eq("correct horse battery")
      expect([ secret.to_param, secret.audit_label, secret.set_by_label ]).to eq([ "SHADETREE_DB_PASSWORD", "Service secret SHADETREE_DB_PASSWORD", operator.email ])
      event = AuditEvent.where(action: Audit::Actions::SERVICE_SECRET_SET).last
      expect(event.changeset).to eq("name" => "SHADETREE_DB_PASSWORD", "replaced" => false)
      expect(event.to_json).not_to include("correct horse")

      described_class.put!(name: "SHADETREE_DB_PASSWORD", value: "another value", actor: operator)
      expect(described_class.count).to eq(1)
      expect(AuditEvent.where(action: Audit::Actions::SERVICE_SECRET_SET).last.changeset["replaced"]).to be(true)

      secret.reload.remove!(actor: operator)
      expect(described_class.count).to eq(0)
      expect(AuditEvent.where(action: Audit::Actions::SERVICE_SECRET_REMOVED).last.changeset).to eq("name" => "SHADETREE_DB_PASSWORD")
    end

    it "refuses a bad or reserved name, and an empty, short, multi-line or oversized value" do
      expect { described_class.put!(name: "lower", value: "v" * 10, actor: operator) }.to raise_error(ActiveRecord::RecordInvalid, /environment variable name/)
      %w[PATH ANSIBLE_SSH_ARGS LD_PRELOAD PYTHONPATH GIT_SSH_COMMAND SSH_AUTH_SOCK].each do |name|
        expect { described_class.put!(name:, value: "v" * 10, actor: operator) }.to raise_error(ActiveRecord::RecordInvalid, /Ansible, ssh, git or Python reads/), name
      end
      [ "", nil, "short", "a\nbcdefghij", "v" * 4097, 12 ].each do |value|
        expect { described_class.put!(name: "GOOD", value:, actor: operator) }.to raise_error(ActiveRecord::RecordInvalid, /one line of text, 8 characters/), value.inspect
      end
      expect(described_class.count).to eq(0)
    end
  end
end

require "rails_helper"

# An instance's services file (P4-ROLES, FR-4.3, ADR 0009): generated, beside its Terraform file, read by
# ansible/inventory.py.
RSpec.describe Generated::ServicesFile do
  let(:repo) { Rails.root.join("..") }
  let(:catalog) { ServiceCatalog.new(repo) }
  let(:postgres) { { app_password: { secret: "SHADETREE_STAGING_DB_PASSWORD" }, app_databases: %w[shadetree_staging shadetree_staging_cable], app_user: "shadetree" } }

  it "renders services in catalog order and inputs in their entry's order, under the generated header" do
    file = described_class.new(tenant: "legacy/shadetree", name: "stg-shadetree", services: { postgres:, docker: {} }, catalog:)
    expect(file.path).to eq("tf-config/projects/shadetree/instance_stg-shadetree.services.yml")
    expect(file.body).to eq(<<~YAML)
      docker: {}
      postgres:
        app_user: shadetree
        app_databases:
        - shadetree_staging
        - shadetree_staging_cable
        app_password:
          secret: SHADETREE_STAGING_DB_PASSWORD
    YAML
    expect(Generated::Header.state(file.content)).to eq(:intact)
    expect(described_class.read(file.content, catalog:)).to eq(file.services)
  end

  it "refuses what the catalog refuses, a dependency left out, and a tenant or name that isn't one" do
    expect { described_class.new(tenant: "legacy/shadetree", name: "x1", services: { postgres: }, catalog:) }
      .to raise_error(ServiceCatalog::Invalid, "postgres needs docker on the same instance")
    expect { described_class.new(tenant: "legacy/shadetree", name: "x1", services: { docker: { shell: "x" } }, catalog:) }.to raise_error(ServiceCatalog::Invalid, /no input shell/)
    expect { described_class.new(tenant: "nope", name: "x1", services: {}, catalog:) }.to raise_error(ArgumentError, /unknown tenant/)
    expect { described_class.new(tenant: "legacy/shadetree", name: "X", services: {}, catalog:) }.to raise_error(ArgumentError, /DNS label/)
  end

  it "reads only an intact file the console wrote" do
    content = described_class.new(tenant: "legacy/shadetree", name: "x1", services: { docker: {} }, catalog:).content
    expect { described_class.read("docker: {}\n", catalog:) }.to raise_error(ServiceCatalog::Invalid, /not a file the console generated/)
    expect { described_class.read(content.sub("docker: {}", "docker: { }"), catalog:) }.to raise_error(ServiceCatalog::Invalid, /edited since/)
    expect { described_class.read(Generated::Header.wrap("- docker\n"), catalog:) }.to raise_error(ServiceCatalog::Invalid, "must map services to their inputs")
    expect(described_class.read(Generated::Header.wrap(""), catalog:)).to eq({})
    expect { described_class.read(Generated::Header.wrap("postgres:\n  app_user: a\n  app_databases: [a]\n  app_password: {secret: A_PW}\n"), catalog:) }
      .to raise_error(ServiceCatalog::Invalid, "postgres needs docker on the same instance") # as the inventory refuses it (R116-11)
  end

  # Main's files as they are, whatever the console has committed to them since (a service added or removed, a VM
  # retired): each is one the console wrote, valid against today's catalog, beside its instance's Terraform file. What
  # each holds is left to the specs that make them, since it changes with every services change (AC-4.1, FR-4.3).
  it "keeps the committed files valid against the catalog, each beside its instance file" do
    files = repo.glob("tf-config/{projects,tenants}/*/instance_*.services.yml")
    expect(files).not_to be_empty # a glob that finds nothing would pass anything
    files.each do |file|
      path = file.relative_path_from(repo).to_s
      expect { described_class.read(file.read, catalog:) }.not_to raise_error, path
      expect(path).to match(described_class::PATH)
      expect(repo.join(path.sub(".services.yml", ".tf"))).to exist, path
    end
  end
end

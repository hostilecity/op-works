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

  it "keeps the committed files valid, matching today's group_vars (AC-4.1, FR-4.3)" do
    files = repo.glob("tf-config/projects/*/instance_*.services.yml").to_h { [ _1.relative_path_from(repo).to_s, described_class.read(_1.read, catalog:) ] }
    expect(files.keys).to contain_exactly(*%w[homealert/instance_security fleet/instance_fleet shadetree/instance_shadetree shadetree/instance_stg-shadetree
                                              platform/instance_console platform/instance_lb].map { "tf-config/projects/#{_1}.services.yml" })
    files.each do |path, services|
      expect(path).to match(described_class::PATH)
      expect(repo.join(path.sub(".services.yml", ".tf"))).to exist
    end
    # What each VM ran when it was imported stays (lb runs Docker for the GitHub Actions runner until #50 moves it, owner
    # 2026-12-06). Services the console adds since, such as backup_agent (change #2, PR #191), are fine: read above
    # already checked each against the catalog and its inputs.
    expect(files.transform_values(&:keys)).to all(satisfy { |path, keys| (keys & %w[docker postgres]) == (path.end_with?("instance_lb.services.yml") ? %w[docker] : %w[docker postgres]) })
    expect(files["tf-config/projects/shadetree/instance_stg-shadetree.services.yml"]["postgres"]).to eq(
      "app_user" => "shadetree", "app_databases" => %w[shadetree_staging shadetree_staging_cache shadetree_staging_queue shadetree_staging_cable],
      "app_password" => { "secret" => "SHADETREE_STAGING_DB_PASSWORD" }, "kamal_network" => "kamal", "kamal_subnet" => "172.30.5.0/24"
    )
    expect(files["tf-config/projects/homealert/instance_security.services.yml"]["postgres"]["app_databases"]).to eq(%w[homealert_production homealert_production_cache homealert_production_queue])
    expect(files["tf-config/projects/platform/instance_console.services.yml"]["postgres"]).to include("app_user" => "console", "kamal_subnet" => "172.30.9.0/24")
  end
end

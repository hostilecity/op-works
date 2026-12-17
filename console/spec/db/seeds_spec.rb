require "rails_helper"

# A new console's database (TENANT-RENAME): db:prepare loads schema.rb, which has no rows, then runs db/seeds.rb. Both
# run here against the real PostgreSQL, inside the example's transaction (PostgreSQL's DDL is transactional), so the
# suite's database is as it was afterwards.
RSpec.describe "db/seeds.rb" do
  around do |example|
    verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    example.run
  ensure
    ActiveRecord::Migration.verbose = verbose
    ActiveRecord::Base.descendants.each(&:reset_column_information)
  end

  # The seeds read which legacy tenants to make from the repository and config/console.yml (Tenant.legacy_names); here
  # they read a layout of the spec's own, never main's tf-config, from which the owner deletes legacy roots.
  let(:repo) { Pathname(Dir.mktmpdir) }

  after { FileUtils.rm_rf(repo) }

  def seed_from(names, deleted: [])
    names.each { FileUtils.mkdir_p(repo.join("tf-config/projects", _1)) }
    console = Rails.configuration.x.console.merge(deleted_legacy_tenants: deleted)
    allow(Tenant).to receive(:legacy_names).and_wrap_original { |original, **| original.call(repo:, console:) }
  end

  it "gives a database built from the schema the four legacy tenants, once however often it runs, and boot then accepts it" do
    seed_from(Tenant::LEGACY_NAMES)
    load Rails.root.join("db/schema.rb")
    expect(Tenant.count).to eq(0)
    expect { Tenants.check_rows!(tasks: []) }.to raise_error(ArgumentError, /no legacy tenants/)

    2.times { Rails.application.load_seed }
    expect(Tenant.ordered.map { _1.slice(:key, :name, :legacy, :root, :state_prefix, :root_written, :deleted_at, :posture, :vlan_id).values })
      .to eq(%w[fleet homealert platform shadetree].map { [ "legacy/#{_1}", _1, true, "tf-config/projects/#{_1}", "projects/#{_1}", true, nil, nil, nil ] })
    expect(Tenants.check_rows!(tasks: [])).to be(true)
    expect(Tenants::Roots.vm).to eq(%w[legacy/fleet legacy/homealert legacy/platform legacy/shadetree])
  end

  it "never gives a new database a legacy tenant deleted in config/console.yml or gone from main" do
    seed_from(%w[homealert fleet platform], deleted: %w[fleet])
    load Rails.root.join("db/schema.rb")
    2.times { Rails.application.load_seed }
    expect(Tenant.ordered.pluck(:key)).to eq(%w[legacy/homealert legacy/platform])
    expect(Tenants.check_rows!(tasks: [])).to be(true)
  end
end

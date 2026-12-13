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

  it "gives a database built from the schema the four legacy tenants, once however often it runs, and boot then accepts it" do
    load Rails.root.join("db/schema.rb")
    expect(Tenant.count).to eq(0)
    expect { Tenants.check_rows!(tasks: []) }.to raise_error(ArgumentError, /no legacy tenants/)

    2.times { Rails.application.load_seed }
    expect(Tenant.ordered.map { _1.slice(:key, :name, :legacy, :root, :state_prefix, :root_written, :deleted_at, :posture, :vlan_id).values })
      .to eq(%w[fleet homealert platform shadetree].map { [ "legacy/#{_1}", _1, true, "tf-config/projects/#{_1}", "projects/#{_1}", true, nil, nil, nil ] })
    expect(Tenants.check_rows!(tasks: [])).to be(true)
    expect(Tenants::Roots.vm).to eq(%w[legacy/fleet legacy/homealert legacy/platform legacy/shadetree])
  end
end

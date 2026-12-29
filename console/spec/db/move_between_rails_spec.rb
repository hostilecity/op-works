require "rails_helper"
require Rails.root.join("db/migrate/20261229030000_move_between_rails.rb").to_s

# The kind of change and the steps are added to what the lists hold by then, which other changes add to as well. Against the real
# PostgreSQL; the example's transaction undoes it all.
RSpec.describe MoveBetweenRails do
  let(:migration) { described_class.new }
  let(:connection) { ActiveRecord::Base.connection }

  around do |example|
    verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    example.run
  ensure
    ActiveRecord::Migration.verbose = verbose
    [ ChangeRequest, TenantRail ].each(&:reset_column_information)
  end

  def held(name) = connection.check_constraints(:change_requests).find { _1.name == name }.expression.scan(/'([^']+)'/).flatten

  it "keeps a kind that another change added meanwhile, both ways, and leaves the lists as the schema has them" do
    before = %w[change_requests_kind change_requests_move_step_known].to_h { [ _1, held(_1) ] }
    migration.migrate(:down)
    expect(held("change_requests_kind")).to include("move").and(satisfy { _1.exclude?("rail_move") })
    expect(held("change_requests_move_step_known")).to include("done").and(satisfy { (_1 & %w[closed carded]).empty? })
    migration.migrate(:up)
    expect(before.keys.to_h { [ _1, held(_1) ] }).to eq(before)

    migration.migrate(:down)
    kinds = held("change_requests_kind") + [ "elsewhere" ]
    connection.remove_check_constraint(:change_requests, name: "change_requests_kind")
    connection.add_check_constraint(:change_requests, "kind IN (#{kinds.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind")
    migration.migrate(:up)
    expect(held("change_requests_kind")).to eq(kinds + [ "rail_move" ])
    migration.migrate(:down)
    expect(held("change_requests_kind")).to eq(kinds)
  end
end

require "rails_helper"
require Rails.root.join("db/migrate/20261217030000_add_fleet_agent_service.rb").to_s

# FLEET-AGENT-SERVICE's columns, both ways, against the real PostgreSQL: each instance's Fleet Security host id is copied from
# the request that created it, as ChangeRequest.creating_request finds it, and the request's sealed token goes. The
# example's transaction undoes it all.
RSpec.describe AddFleetAgentService do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new }

  around do |example|
    verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    example.run
  ensure
    ActiveRecord::Migration.verbose = verbose
    Instance.reset_column_information
    ChangeRequest.reset_column_information
  end

  before { migration.migrate(:down) }

  def quote(value) = connection.quote(value)

  def instance!(name, in_git: true)
    connection.execute("INSERT INTO instances (tenant, name, address, in_git, created_at, updated_at) VALUES ('legacy/fleet', #{quote(name)}, #{quote("module.#{name}")}, #{in_git}, now(), now())")
  end

  def change!(kind, name, merged_at:, host: nil)
    connection.execute(<<~SQL)
      INSERT INTO change_requests (root, title, kind, files, state, requested_by_type, requested_by_label, target_path, merge_sha, merged_at, fleet_host_id, created_at, updated_at)
      VALUES ('legacy/fleet', 'x', #{quote(kind)}, '[]'::jsonb, 'applied', 'system', 'system', #{quote("tf-config/projects/fleet/instance_#{name}.tf")}, #{quote(merged_at && 'c' * 40)},
              #{merged_at ? quote(merged_at) : 'NULL'}, #{host || 'NULL'}, now(), now())
    SQL
  end

  it "copies each instance's host id from the request that created it, drops the sealed token, and goes back" do
    %w[agent resized bare retired unmerged].each { instance!(_1) }
    instance!("gone", in_git: false)
    change!("request", "gone", merged_at: 2.days.ago, host: 1)
    change!("request", "agent", merged_at: 2.days.ago, host: 245)
    change!("request", "resized", merged_at: 2.days.ago, host: 246)
    change!("resize", "resized", merged_at: 1.day.ago)
    change!("request", "bare", merged_at: 2.days.ago)
    change!("request", "retired", merged_at: 2.days.ago, host: 247)
    change!("retire", "retired", merged_at: 1.day.ago)
    change!("request", "unmerged", merged_at: nil, host: 248)
    connection.execute(<<~SQL)
      INSERT INTO change_requests (root, title, kind, files, state, fleet_state, requested_by_type, requested_by_label, target_path, created_at, updated_at)
      VALUES ('legacy/fleet', 'Request web', 'request', '[]'::jsonb, 'proposing', 'registering', 'system', 'system', 'tf-config/projects/fleet/instance_web.tf', now(), now())
    SQL
    %w[queued running succeeded].each do |state|
      connection.execute("INSERT INTO runs (job_type, state, parameters, started_by_type, started_by_label, created_at, updated_at) " \
                         "VALUES ('fleet_preregister', '#{state}', '{}'::jsonb, 'system', 'system', now(), now())")
    end

    migration.migrate(:up)
    Instance.reset_column_information
    expect(Instance.order(:name).pluck(:name, :fleet_host_id)).to eq([ [ "agent", 245 ], [ "bare", nil ], [ "gone", nil ], [ "resized", 246 ], [ "retired", nil ], [ "unmerged", nil ] ])
    expect(connection.column_exists?(:instances, :fleet_agent)).to be(false)
    # A request still pre-registering can't go on: it fails, saying why, and its run ends.
    expect(connection.select_rows("SELECT state, fleet_state, failure FROM change_requests WHERE title = 'Request web'"))
      .to eq([ [ "failed", "register_failed", described_class::STOPPED ] ])
    expect(connection.select_rows("SELECT state, failure_reason FROM runs WHERE job_type = 'fleet_preregister' ORDER BY id")).to eq([ %w[failed refused], %w[failed refused], [ "succeeded", nil ] ])
    expect(connection.column_exists?(:change_requests, :token_box)).to be(false)

    migration.migrate(:down)
    expect(connection.column_exists?(:instances, :fleet_host_id)).to be(false)
    expect(connection.column_exists?(:change_requests, :token_box)).to be(true)
    migration.migrate(:up)
  end
end

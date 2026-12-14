require "rails_helper"
require Rails.root.join("db/migrate/20261214120000_add_one_shape_to_instances.rb").to_s

# VM-ONE-SHAPE's columns on instances, both ways, against the real PostgreSQL: guest_grows_disk is copied from each
# instance's creating request, as ChangeRequest.creating_request finds it. The example's transaction undoes it all.
RSpec.describe AddOneShapeToInstances do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new }

  around do |example|
    verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    example.run
  ensure
    ActiveRecord::Migration.verbose = verbose
    Instance.reset_column_information
  end

  before { migration.migrate(:down) }

  def quote(value) = connection.quote(value)

  def instance!(tenant, name, in_git: true)
    connection.execute("INSERT INTO instances (tenant, name, address, in_git, created_at, updated_at) VALUES (#{quote(tenant)}, #{quote(name)}, #{quote("module.#{name}")}, #{in_git}, now(), now())")
  end

  def change!(root, kind, name, merged_at:, grows: false, folder: "tf-config/projects/fleet")
    connection.execute(<<~SQL)
      INSERT INTO change_requests (root, title, kind, files, state, requested_by_type, requested_by_label, target_path, merge_sha, merged_at, guest_grows_disk, created_at, updated_at)
      VALUES (#{quote(root)}, 'x', #{quote(kind)}, '[]'::jsonb, 'applied', 'system', 'system', #{quote("#{folder}/instance_#{name}.tf")}, #{quote(merged_at && 'c' * 40)},
              #{merged_at ? quote(merged_at) : 'NULL'}, #{grows}, now(), now())
    SQL
  end

  it "copies whether each instance grows its disk from the request that created it, and goes back" do
    %w[grown resized imported retired unmerged].each { instance!("legacy/fleet", _1) }
    instance!("legacy/fleet", "gone", in_git: false) # out of git: no instance file, as Instance#instance_file has it
    change!("legacy/fleet", "request", "gone", merged_at: 2.days.ago, grows: true)
    change!("legacy/fleet", "request", "grown", merged_at: 2.days.ago, grows: true)
    change!("legacy/fleet", "request", "resized", merged_at: 2.days.ago, grows: true)
    change!("legacy/fleet", "resize", "resized", merged_at: 1.day.ago)
    change!("legacy/fleet", "resize", "imported", merged_at: 1.day.ago)
    change!("legacy/fleet", "request", "retired", merged_at: 2.days.ago, grows: true)
    change!("legacy/fleet", "retire", "retired", merged_at: 1.day.ago)
    change!("legacy/fleet", "request", "unmerged", merged_at: nil, grows: true)
    change!("legacy/shadetree", "request", "imported", merged_at: 2.days.ago, grows: true, folder: "tf-config/projects/shadetree") # another root's file

    migration.migrate(:up)
    Instance.reset_column_information
    expect(Instance.order(:name).pluck(:name, :guest_grows_disk, :disk_label, :disk_count)).to eq([
      [ "gone", false, nil, nil ], [ "grown", true, nil, nil ], [ "imported", false, nil, nil ], [ "resized", true, nil, nil ], [ "retired", false, nil, nil ], [ "unmerged", false, nil, nil ]
    ])

    migration.migrate(:down)
    expect(connection.column_exists?(:instances, :guest_grows_disk)).to be(false)
    expect(connection.column_exists?(:instances, :disk_label)).to be(false)
    migration.migrate(:up)
  end
end

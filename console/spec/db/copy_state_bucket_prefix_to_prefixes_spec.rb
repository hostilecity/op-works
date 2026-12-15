require "rails_helper"
require Rails.root.join("db/migrate/20261214150000_copy_state_bucket_prefix_to_prefixes.rb").to_s

# The state bucket's prefix saved before TENANT-CREATE (#246) copied to prefixes, both ways, against the real
# PostgreSQL. The example's transaction undoes it all.
RSpec.describe CopyStateBucketPrefixToPrefixes do
  let(:migration) { described_class.new }

  around do |example|
    verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    example.run
  ensure
    ActiveRecord::Migration.verbose = verbose
  end

  def settings(provider) = Integration.find_by!(provider:).settings

  it "copies prefix to prefixes once, leaves a saved prefixes and other providers alone, and goes back" do
    Integration.new(provider: "state_bucket", settings: { "bucket" => "tf-state-example", "prefix" => "projects/" }).save!(validate: false)
    Integration.new(provider: "backup_bucket", settings: { "bucket" => "backups", "prefix" => "pgdump/" }).save!(validate: false)

    migration.migrate(:up)
    expect(settings("state_bucket")).to eq("bucket" => "tf-state-example", "prefix" => "projects/", "prefixes" => [ "projects/" ])
    expect(Integration.for("state_bucket").catalog.fields.all? { settings("state_bucket").key?(_1.name) }).to be(true)
    expect(settings("backup_bucket")).to eq("bucket" => "backups", "prefix" => "pgdump/")
    migration.migrate(:up) # again: nothing changes
    expect(settings("state_bucket")["prefixes"]).to eq([ "projects/" ])

    migration.migrate(:down)
    expect(settings("state_bucket")).to eq("bucket" => "tf-state-example", "prefix" => "projects/")

    Integration.where(provider: "state_bucket").update_all(settings: { "bucket" => "tf-state-example", "prefixes" => [ "projects/", "tenants/" ] })
    migration.migrate(:up)
    migration.migrate(:down)
    expect(settings("state_bucket")).to eq("bucket" => "tf-state-example", "prefixes" => [ "projects/", "tenants/" ])
  end
end

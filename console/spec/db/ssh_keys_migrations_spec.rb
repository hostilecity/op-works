require "rails_helper"
require Rails.root.join("db/migrate/20261228230000_put_deploy_keys_on_instances.rb").to_s
require Rails.root.join("db/migrate/20261229000000_read_ssh_keys.rb").to_s
require Rails.root.join("db/migrate/20261229003000_add_personal_ssh_keys.rb").to_s
require Rails.root.join("db/migrate/20261229004000_give_instances_their_deploy_keys.rb").to_s
require Rails.root.join("db/migrate/20261229009000_rotate_the_consoles_key.rb").to_s

# Each migration of SSH-KEYS adds its own types to the lists the database checks, whatever they hold by then, and takes only those
# off again: another branch's migration may run before it, after it or between the two.
RSpec.describe "The migrations of SSH-KEYS" do
  # What each adds, by table.
  added = { PutDeployKeysOnInstances => { change_requests: %w[deploy_key], runs: %w[ssh_keys] },
            ReadSshKeys => { runs: %w[ssh_keys_read] },
            AddPersonalSshKeys => { change_requests: %w[ssh_key] },
            RotateTheConsolesKey => { runs: %w[console_key] } }

  let(:constraints) { { change_requests: %w[kind change_requests_kind], runs: %w[job_type runs_job_type_listed] } }

  def connection = ActiveRecord::Base.connection

  def listed(table) = connection.check_constraints(table).find { _1.name == constraints[table].last }.expression.scan(/'([^']+)'/).flatten

  def list!(table, values)
    column, name = constraints.fetch(table)
    connection.remove_check_constraint(table, name:)
    connection.add_check_constraint(table, "#{column} IN (#{values.map { "'#{_1}'" }.join(', ')})", name:)
  end

  around do |example|
    ActiveRecord::Migration.new.suppress_messages { example.run }
  ensure
    [ ChangeRequest, Run, Instance, SshKey, ConsoleKeyRotation ].each(&:reset_column_information)
  end

  added.each do |migration, lists|
    it "keeps another's types, both ways (#{migration})" do
      lists.each_key { |table| list!(table, [ *listed(table), "another" ]) }
      before = lists.to_h { |table, _| [ table, listed(table) ] }
      migration.new.migrate(:down)
      lists.each { |table, own| expect(listed(table)).to eq(before[table] - own) }
      lists.each_key { |table| list!(table, [ *listed(table), "later" ]) }
      migration.new.migrate(:up)
      lists.each { |table, own| expect(listed(table)).to match_array([ *before[table], "later" ]).and include(*own) }
    end
  end

  it "isn't rolled back while the console's key is being rotated, whose sealed halves would go with it" do
    rotation = ConsoleKeyRotation.create!(old_public_key: public_key, old_fingerprint: console_key)
    expect { RotateTheConsolesKey.new.migrate(:down) }.to raise_error(ActiveRecord::IrreversibleMigration)
    rotation.update!(state: "stopped")
    expect { RotateTheConsolesKey.new.migrate(:down) }.not_to raise_error
  end

  # DEPLOY-KEY-INSTANCE: an instance keeps the key it has. The release before this one goes on with its tenant's meanwhile.
  it "gives each instance the tenant's key it has, or was promised, as its own, and takes nothing from the release before" do
    %w[shop blog].each { |name| new_tenant!(name) }
    key = ->(tenant, pair, **more) { SshKey.create!(kind: "deploy", tenant:, name: tenant, public_key: public_key(pair), fingerprint: console_key(pair), made_by_label: "jane@example.com", made_at: Time.utc(2026, 12, 28, 9), **more) }
    key.("shop", :first)
    key.("blog", :second, everywhere_at: Time.current)
    instance = ->(tenant, name, **more) { Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, **more) }
    has = [ { "fingerprint" => console_key } ]
    instance.("shop", "web-1", ssh_keys: has)
    instance.("shop", "db-1", ssh_keys: [ { "fingerprint" => console_key(:third) } ])
    instance.("shop", "gone-1", ssh_keys: has, removed_at: Time.current)
    instance.("blog", "app-1", power_state: "off")
    new_tenant!("ci")
    instance.("ci", "app-2", ssh_keys: has) # which kept shop's when it moved
    migration = GiveInstancesTheirDeployKeys.new
    migration.migrate(:down)
    migration.migrate(:up)
    Instance.reset_column_information
    own = ->(pair) { { "public_key" => public_key(pair), "fingerprint" => console_key(pair), "by" => "jane@example.com", "at" => "2026-12-28T09:00:00Z" } }
    expect(Instance.where(tenant: %w[shop blog ci]).pluck(:name, :deploy_key).to_h).to eq("web-1" => own.(:first), "db-1" => nil, "gone-1" => nil, "app-1" => own.(:second), "app-2" => own.(:first))
    expect([ SshKey.where(kind: "deploy").count, Tenant.column_names.include?("deploy_key_not_needed") ]).to eq([ 2, true ])
  end
end

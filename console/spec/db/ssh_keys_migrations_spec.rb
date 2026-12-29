require "rails_helper"
require Rails.root.join("db/migrate/20261228230000_put_deploy_keys_on_instances.rb").to_s
require Rails.root.join("db/migrate/20261229000000_read_ssh_keys.rb").to_s
require Rails.root.join("db/migrate/20261229001000_take_ssh_keys_off.rb").to_s
require Rails.root.join("db/migrate/20261229003000_add_personal_ssh_keys.rb").to_s

# Each migration of SSH-KEYS adds its own types to the lists the database checks, whatever they hold by then, and takes only those
# off again: another branch's migration may run before it, after it or between the two.
RSpec.describe "The migrations of SSH-KEYS" do
  # What each adds, by table.
  added = { PutDeployKeysOnInstances => { change_requests: %w[deploy_key], runs: %w[ssh_keys] },
            ReadSshKeys => { runs: %w[ssh_keys_read] },
            TakeSshKeysOff => { runs: %w[ssh_keys_remove] },
            AddPersonalSshKeys => { change_requests: %w[ssh_key] } }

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
    [ ChangeRequest, Run, Instance, SshKey ].each(&:reset_column_information)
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
end

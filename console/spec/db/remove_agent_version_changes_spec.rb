require "rails_helper"
require Rails.root.join("db/migrate/20261217090000_remove_agent_version_changes.rb").to_s

# The fleet agent version changes stay for their history (owner, 2026-12-17; review of #337): the migration deletes
# nothing and keeps runs.agent_version, and refuses to run while one is still open, which nothing could finish after it.
RSpec.describe RemoveAgentVersionChanges do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new }

  around do |example|
    verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    example.run
  ensure
    ActiveRecord::Migration.verbose = verbose
  end

  def change!(state)
    connection.select_value(<<~SQL)
      INSERT INTO change_requests (root, title, kind, files, state, requested_by_type, requested_by_label, target_path, approved_plan_hash, created_at, updated_at)
      VALUES ('legacy/fleet', 'Fleet agent 0.2.0 for new instances', 'agent_version', '[{"agent_version": "0.2.0"}]'::jsonb, #{connection.quote(state)}, 'system', 'system',
              #{connection.quote("tf-config/generated/fleet_agent.tfvars##{state}")}, #{connection.quote('f' * 64)}, now(), now())
      RETURNING id
    SQL
  end

  it "keeps every agent_version change and runs.agent_version, and goes back by doing nothing" do
    applied = change!("applied")
    rejected = change!("rejected")
    migration.migrate(:up)
    expect(ChangeRequest.where(kind: "agent_version").pluck(:id)).to contain_exactly(applied, rejected)
    expect(Run.column_names).to include("agent_version")
    migration.migrate(:down)
    expect(ChangeRequest.where(kind: "agent_version").count).to eq(2)
  end

  it "refuses to run while an agent_version change is still open, naming each" do
    change!("applied")
    first = change!("waiting_for_approval")
    expect { migration.migrate(:up) }.to raise_error(ActiveRecord::MigrationError, /Fleet agent version change ##{first} is still open: reject it on its page, or let the apply finish/)
    second = change!("applying")
    third = change!("proposing")
    expect { migration.migrate(:up) }.to raise_error(ActiveRecord::MigrationError, /changes ##{first}, ##{second}, and ##{third} are still open: reject them on their page/)
  end
end

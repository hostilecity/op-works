# GITHUB-APP-REPLACES-TOKEN: the GitHub App integration does the infrastructure repository's work, so the fine-grained
# token integration goes. Its row, with its sealed token, is deleted (audited, as the system), its open alerts are
# resolved (integration.github.*, never github_app's), and the provider is no longer allowed. Its runs and audit entries
# stay. Revoke the token on GitHub too.
class RemoveGithubTokenIntegration < ActiveRecord::Migration[8.1]
  BEFORE = %w[vsphere github cloudflare state_bucket fleet_cmdb opnsense vm_access backup_bucket vsphere_network github_app].freeze
  AFTER = (BEFORE - [ "github" ]).freeze

  def up
    execute(<<~SQL)
      INSERT INTO audit_events (actor_type, actor_label, action, target_type, target_id, target_label, changeset, secrets_changed)
      SELECT 'system', 'system', 'integration.changed', 'Integration', id, 'GitHub token',
             jsonb_build_object('repository', jsonb_build_array(settings -> 'repository', NULL)), CASE WHEN credential_box IS NULL THEN '{}'::varchar[] ELSE '{token}'::varchar[] END
      FROM integrations WHERE provider = 'github'
    SQL
    execute("DELETE FROM integrations WHERE provider = 'github'")
    execute("UPDATE alerts SET resolved_at = now(), updated_at = now() WHERE key LIKE 'integration.github.%' AND resolved_at IS NULL")
    replace(AFTER)
  end

  def down = replace(BEFORE)

  private

  def replace(keys)
    remove_check_constraint :integrations, name: "integrations_provider_known"
    add_check_constraint :integrations, "provider IN (#{keys.map { "'#{_1}'" }.join(', ')})", name: "integrations_provider_known"
  end
end

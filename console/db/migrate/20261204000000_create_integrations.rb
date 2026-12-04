# Integrations (P1-INTEGRATIONS, FR-S.5): one row per provider. Settings are plain connection details; the credential is
# a sealed box (CredentialBox) the web app can write but never read. The last connection test is kept with its
# results, so Settings shows status, last successful check and credential age without the worker.
class CreateIntegrations < ActiveRecord::Migration[8.1]
  PROVIDERS = %w[vsphere github cloudflare state_bucket fleet_cmdb].freeze

  def change
    create_table :integrations do |t|
      t.string :provider, null: false, limit: 32, index: { unique: true }
      t.jsonb :settings, null: false, default: {}
      t.binary :credential_box # sealed; null until a credential is saved
      t.datetime :credential_set_at
      t.datetime :credential_expires_at # learnt by a test, where the provider says (a GitHub token's expiry)
      t.references :last_check_run, foreign_key: { to_table: :runs, on_delete: :nullify }
      t.string :last_check_state, limit: 16 # passed, failed
      t.datetime :last_checked_at
      t.datetime :last_success_at
      t.jsonb :check_results, null: false, default: []
      t.timestamps
    end
    add_check_constraint :integrations, "provider IN (#{PROVIDERS.map { "'#{_1}'" }.join(', ')})", name: "integrations_provider_known"
    add_check_constraint :integrations, "jsonb_typeof(settings) = 'object'", name: "integrations_settings_is_object"
    add_check_constraint :integrations, "jsonb_typeof(check_results) = 'array'", name: "integrations_check_results_is_array"
    add_check_constraint :integrations, "last_check_state IS NULL OR last_check_state IN ('passed', 'failed')", name: "integrations_check_state_valid"
    add_check_constraint :integrations, "(credential_box IS NULL) = (credential_set_at IS NULL)", name: "integrations_credential_has_time"

    # The connection test is a catalog job (ADR 0003, amended), and a failed check is its own reason.
    remove_check_constraint :runs,
      "job_type IN ('plan', 'apply', 'image_build', 'service_check', 'service_apply', 'backup_apply', 'restore_test')", name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN ('plan', 'apply', 'image_build', 'service_check', 'service_apply', 'backup_apply', 'restore_test', 'integration_check')",
      name: "runs_job_type_listed"
    remove_check_constraint :runs,
      "failure_reason IS NULL OR failure_reason IN ('interrupted', 'not_queued', 'exit_status', 'error', 'locked')", name: "runs_failure_reason_known"
    add_check_constraint :runs, "failure_reason IS NULL OR failure_reason IN ('interrupted', 'not_queued', 'exit_status', 'error', 'locked', 'check_failed')",
      name: "runs_failure_reason_known"
  end
end

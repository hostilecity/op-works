# The single entry point for the append-only audit log (FR-S.4, P1-AUDIT), as in Fleet Security.
#
#   OperatorAllowlistEntry.transaction do
#     entry = create!(...)
#     Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::OPERATOR_ALLOWED, target: entry, changes: { "email" => [ nil, entry.email ] })
#   end
#
# Audit.record must run inside the transaction that makes the change, so a change can never be committed without its
# entry or an entry without its change.
#
# changes: { "field" => [before, after] } for edits, or any JSON-serialisable hash of facts. Secrets never go in it:
# name them in secrets: instead, and the log shows the names only ("secrets changed: api_token"). A key that looks like
# a secret raises outside production, so the mistake is caught by tests, and is filtered in production.
module Audit
  class Error < StandardError; end
  class NotInTransaction < Error; end
  class UnknownAction < Error; end
  class SecretInChangeset < Error; end

  # The actor for changes made by the server itself (console tasks, scheduled jobs).
  SYSTEM = :system

  module_function

  # actor: Audit::SYSTEM or an Operator. target: the record the action is about, or nil. target_label: what the target
  # is called, when it has no audit_label of its own.
  def record(actor:, action:, target: nil, target_label: nil, changes: {}, secrets: [])
    raise UnknownAction, "unknown audit action #{action.inspect}" unless Actions::ALL.include?(action)
    raise NotInTransaction, "Audit.record must run inside the transaction that makes the change" unless AuditEvent.connection.transaction_open?

    actor_type, actor_id = actor_columns(actor)
    AuditEvent.create!(
      actor_type:, actor_id:, actor_label: actor == SYSTEM ? "system" : actor.email, action:,
      target_type: target&.class&.name, target_id: target&.id,
      target_label: (target_label || target.try(:audit_label))&.to_s&.first(254),
      changeset: Scrubber.call(changes.as_json, mode: secret_mode),
      secrets_changed: Array(secrets).map(&:to_s).uniq.sort,
      request_id: Current.request_id
    )
  end

  def secret_mode = Rails.env.production? ? :filter : :raise

  def actor_columns(actor)
    return [ "system", nil ] if actor == SYSTEM
    raise ArgumentError, "audit actor must be Audit::SYSTEM or a saved Operator" unless actor.is_a?(Operator) && actor.id

    [ "operator", actor.id ]
  end
end

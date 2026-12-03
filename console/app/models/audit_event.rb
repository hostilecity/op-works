# One row of the append-only audit log (FR-S.4). Write with Audit.record only. Saved events are read-only here, and a
# database trigger refuses UPDATE, DELETE and TRUNCATE on the table (db/triggers).
class AuditEvent < ApplicationRecord
  ACTOR_TYPES = %w[operator system].freeze

  validates :actor_type, inclusion: { in: ACTOR_TYPES }
  validates :action, inclusion: { in: Audit::Actions::ALL }

  def readonly? = persisted? || super

  def delete = raise(ActiveRecord::ReadOnlyRecord, "audit events cannot be deleted")

  def system? = actor_type == "system"

  def label = Audit::Actions.label(action)
end

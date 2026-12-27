# What a backup_check or restore_test run found for one instance (P5-RUNS, FR-5.4). state: ok; waiting (no backup
# yet since the policy was applied); problem (a timer stopped, a backup failed or is overdue, WAL archiving off or
# failing); failed (the run itself couldn't finish, or the restore test failed).
class BackupCheck < ApplicationRecord
  KINDS = %w[status restore_test].freeze
  STATES = %w[ok waiting problem failed].freeze

  belongs_to :run, optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :state, inclusion: { in: STATES }

  def self.latest(tenant, name, kind) = where(tenant:, name:, kind:).order(:checked_at, :id).last

  # The latest check of a kind for each instance among these, by [tenant, name], in one query (INSTANCES-TABLE).
  def self.latest_by_instance(kind, tenants:, names:)
    select("DISTINCT ON (tenant, name) backup_checks.*").where(kind:, tenant: tenants, name: names)
      .order(:tenant, :name, checked_at: :desc, id: :desc).index_by { [ _1.tenant, _1.name ] }
  end

  # How a problem says that a backup is overdue (Runs::BackupCheckJob).
  OVERDUE = /: overdue(?: for a \w+ backup)?\.\z/

  # Whether all it found is a backup overdue.
  def only_overdue? = state == "problem" && problems.any? && problems.all? { _1.match?(OVERDUE) }

  # Whether that is on an instance that has been stopped or started since: none was due while it was off, and no check runs
  # then that would say so.
  def overtaken?(instance) = only_overdue? && (instance.stopped_here? || InstanceStarts.names_since(checked_at).include?(name))

  # Whether that instance runs again: it is checked once it has for a while (BackupChecksJob), and until then this says nothing.
  def checked_again_soon?(instance) = instance.running? && overtaken?(instance)

  def ok? = state == "ok"
end

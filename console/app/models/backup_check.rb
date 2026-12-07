# What a backup_check or restore_test run found for one instance (P5-RUNS, FR-5.4). state: ok; waiting (no backup
# yet since the policy was applied); problem (a timer stopped, a backup failed or is overdue, WAL archiving off or
# failing); failed (the run itself couldn't finish, or the restore test failed).
class BackupCheck < ApplicationRecord
  KINDS = %w[status restore_test].freeze
  STATES = %w[ok waiting problem failed].freeze

  belongs_to :run, optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :state, inclusion: { in: STATES }

  def self.latest(project, name, kind) = where(project:, name:, kind:).order(:checked_at, :id).last

  def ok? = state == "ok"
end

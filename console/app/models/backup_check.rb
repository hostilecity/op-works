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

  # The first moment that pgBackRest can restore to, to the minute, or nil when it isn't known: the oldest backup kept must have
  # ended before it, or pgBackRest would take the newest one instead. A check from before that end was recorded says when that
  # backup began (restore_from), which counts only with how long it took.
  def restores_from
    ended = details.to_h["oldest_ended"]&.then { Time.zone.parse(_1) } || first_ended
    ended && ended.change(sec: 0) + 1.minute
  end

  def ok? = state == "ok"

  private

  def first_ended
    began = details.to_h["restore_from"]&.then { Time.zone.parse(_1) } or return
    Array(details["backups"]).find { _1["seconds"] && Time.zone.parse(_1["at"]) - _1["seconds"] == began }&.then { Time.zone.parse(_1["at"]) }
  end
end

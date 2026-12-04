# The pause a deploy sets (P1-DEPLOY, DEC-11). Kamal boots the new worker before the old one stops, so the two
# overlap: while paused, no run starts on either (Run#claim!), and queued runs wait. A deploy may not pause while an
# apply, image build or restore is running: it would have to wait for it or cut it off.
#
# The pause and every claim take the same PostgreSQL advisory lock (the pause exclusively, claims shared), so no run
# can start between the pause's check for busy runs and the flag being set. A flag older than STALE_AFTER is ignored
# and cleared by the worker, so a deploy that died before resuming can't stop the console for good.
class DeployPause < ApplicationRecord
  BUSY_JOB_TYPES = %w[apply image_build restore_test].freeze
  STALE_AFTER = 1.hour
  LOCK = "console:deploy-pause".freeze

  Result = Data.define(:paused, :busy)

  # Pauses unless a busy run is running. Returns Result: paused true, or false with the busy runs.
  def self.pause!(revision:, now: Time.current)
    transaction do
      take_lock(shared: false)
      busy = Run.where(state: "running", job_type: BUSY_JOB_TYPES).order(:id).to_a
      next Result.new(paused: false, busy:) if busy.any?

      upsert({ id: 1, paused_at: now, revision: }, unique_by: :id)
      Result.new(paused: true, busy: [])
    end
  end

  def self.resume! = where(id: 1).delete_all.positive?

  def self.current(now: Time.current) = find_by(id: 1)&.then { _1.paused_at > now - STALE_AFTER ? _1 : nil }

  def self.paused?(now: Time.current) = current(now:).present?

  # Removes a flag a deploy left behind (Runs.recover_interrupted!). Returns whether it removed one.
  def self.clear_stale!(now: Time.current) = where(paused_at: ...(now - STALE_AFTER)).delete_all.positive?

  # Inside a transaction: the claim's side of the lock.
  def self.take_lock(shared:)
    connection.select_value(sanitize_sql([ "SELECT #{shared ? 'pg_advisory_xact_lock_shared' : 'pg_advisory_xact_lock'}(hashtext(?))", LOCK ]))
  end
end

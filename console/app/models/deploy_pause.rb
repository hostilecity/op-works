# The pause a deploy sets (P1-DEPLOY, DEC-11). Kamal boots the new worker before the old one stops, so the two
# overlap: while paused, no run starts on either (Run#claim!), and queued runs wait. A deploy may not pause while an
# apply, image build, restore or anything else that changes infrastructure is running: it would have to wait for it or
# cut it off.
#
# The pause and every claim take the same PostgreSQL advisory lock (the pause exclusively, claims shared), so no run
# can start between the pause's check for busy runs and the flag being set. A flag older than the longest a deploy can
# take (stale_after: the worker's stop timeout plus 30 minutes, review R74-8) is ignored and cleared by the worker, so a
# deploy that died before resuming can't stop the console for good.
#
# A resume takes the pause's side of the lock too: a cancelled deploy's pause may still wait for it, and must be there to be removed,
# not come after. Each takes the lock before anything else that another could wait for, so they can't wait for each other.
class DeployPause < ApplicationRecord
  # The job types that change nothing. Every other type changes infrastructure, so a deploy is refused while one runs
  # (FR-1.1, review R74-4): a new job type is busy until it is listed here, and the spec asks for it to be put in one
  # list or the other. The postgres, runner and tunnel reads change nothing on their VM (tunnel_read's report is a
  # private temporary file it removes). The proposes write to GitHub; propose can also power back on an instance an
  # earlier run powered off for a Grow (ProposeJob#execute), which the old worker finishes as it stops.
  READ_ONLY_JOB_TYPES = %w[plan propose service_check service_propose integration_check alias_sync repository_read size_check backup_check postgres_read runner_read tunnel_read docker_read container_logs ssh_keys_read].freeze
  LOCK = "console:deploy-pause".freeze
  # How long a resume waits for the lock, and only for that: well within the 30 seconds that bin/deploy-pause gives the call.
  RESUME_WAIT = 10.seconds

  Result = Data.define(:paused, :busy)

  # Pauses unless a busy run is running. Returns Result: paused true, or false with the busy runs.
  def self.pause!(revision:, now: Time.current)
    transaction do
      take_lock(shared: false)
      # A parked run (an apply waiting for CI before its merge) has changed nothing yet, and its job, back, unparks only
      # once the pause is lifted (Run#unpark!): a deploy may go ahead while it waits.
      busy = Run.where(state: "running", parked_until: nil).where.not(job_type: READ_ONLY_JOB_TYPES).order(:id).to_a
      next Result.new(paused: false, busy:) if busy.any?

      upsert({ id: 1, paused_at: now, revision: }, unique_by: :id)
      Result.new(paused: true, busy: [])
    end
  end

  # Whether there was one to remove. When something holds the lock for longer than RESUME_WAIT, the flag that is there goes all the
  # same: the clean-up of every deploy depends on this.
  def self.resume!
    transaction do
      connection.execute("SET LOCAL lock_timeout = #{RESUME_WAIT.in_milliseconds.to_i}")
      begin
        transaction(requires_new: true) { take_lock(shared: false) }
      rescue ActiveRecord::LockWaitTimeout
        Rails.logger.warn("Resuming without the deploy pause's lock: something held it for #{RESUME_WAIT.inspect}")
      end
      connection.execute("SET LOCAL lock_timeout = 0") # what follows, here and in the caller's transaction, waits as it always did
      where(id: 1).delete_all.positive?
    end
  end

  # WORKER_STOP_TIMEOUT reaches both roles (config/deploy.yml): a deploy may wait that long for the old worker.
  def self.stale_after = Integer(ENV.fetch("WORKER_STOP_TIMEOUT", "10800")).seconds + 30.minutes

  def self.current(now: Time.current) = find_by(id: 1)&.then { _1.paused_at > now - stale_after ? _1 : nil }

  def self.paused?(now: Time.current) = current(now:).present?

  # Removes a flag a deploy left behind (Runs.recover_interrupted!). Returns whether it removed one.
  def self.clear_stale!(now: Time.current) = where(paused_at: ...(now - stale_after)).delete_all.positive?

  # Inside a transaction: the claim's side of the lock.
  def self.take_lock(shared:)
    connection.execute(sanitize_sql([ "SELECT #{shared ? 'pg_advisory_xact_lock_shared' : 'pg_advisory_xact_lock'}(hashtext(?))", LOCK ]))
  end
end

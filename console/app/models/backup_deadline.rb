# Which run of an instance's backup schedule should have ended by now (LOCAL-TIME, FR-5.4), so a missed night shows after
# that night's run and not a day later. For BackupChecksJob, which checks once it has passed, and Runs::BackupCheckJob,
# which finds a newest backup from before it overdue.
class BackupDeadline
  # How long after its time a run may still be on its way: its timer's random delay, and the backup itself.
  MARGIN = 2.hours

  def initialize(tenant:, name:, inputs:, now: Time.current)
    @tenant = tenant
    @name = name
    @schedule = BackupSchedule.new(inputs)
    @now = now
  end

  # When that run was due, or nil when the services were changed after it, or main has a change of them not applied yet: it
  # may have been due by a schedule that the instance hadn't got.
  def due
    return @due if defined?(@due)

    due = @schedule.last_due(@now - MARGIN)
    @due = (due if due && !changed_since?(due))
  end

  # Whether a check from checked_at was too early to say anything of that run.
  def unchecked?(checked_at) = due.present? && checked_at < due + MARGIN

  # Whether a policy that no check has looked at can be looked at now: its first run has had its time, or a day's check has
  # come since its instance got it, which before may still be being set up. recorded_at: when the console first saw its services.
  def first_check?(recorded_at, daily)
    since = [ recorded_at, changes.where(state: "applied").maximum(:updated_at) ].compact.max
    !unsettled? && (since < daily || @schedule.next_at(now: since) + MARGIN <= @now)
  end

  # Whether main has services that the instance hasn't got yet.
  def unsettled? = changes.pending.where.not(merge_sha: nil).exists?

  private

  def changes = ChangeRequest.where(kind: "services", target_path: Generated::ServicesFile.path_for(@tenant, @name))

  def changed_since?(time) = unsettled? || changes.where(state: "applied").exists?(updated_at: time..)
end

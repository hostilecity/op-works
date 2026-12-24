# An instance's backups over the last 14 nights (NEW-LOOK; mockup instance-page-v3.html), only from what the console's own
# backup checks recorded (BackupCheck, daily and when asked; none is ever deleted, so it goes back to the instance's first).
# A night is :ok when a check found a backup made that day (UTC), :bad when that day's last check found a problem, and nil
# when nothing is recorded: never checked, a check that failed itself, or no backup due.
class BackupNights
  NIGHTS = 14

  def initialize(instance, now: Time.current)
    @instance = instance
    @today = now.utc.to_date
  end

  # Oldest first. Today is one of them once it has been checked.
  def states = (@states ||= days.map { state(_1) })

  # The same to a screen reader.
  def words
    parts = [ [ states.count(:ok), "with a backup" ], [ states.count(:bad), "with a problem" ], [ states.count(nil), "with nothing recorded" ] ]
    "Last #{NIGHTS} nights: #{parts.reject { _1.first.zero? }.map { _1.join(' ') }.join(', ')}"
  end

  private

  def days
    last = by_day.key?(@today) ? @today : @today - 1
    ((last - NIGHTS + 1)..last).to_a
  end

  def state(day)
    return :bad if by_day[day]&.last&.state == "problem"

    :ok if backed_up.include?(day)
  end

  def checks
    @checks ||= BackupCheck.where(kind: "status", tenant: @instance.tenant, name: @instance.name, checked_at: (@today - NIGHTS).beginning_of_day..)
                           .order(:checked_at, :id).select(:id, :state, :checked_at, :last_backup_at).to_a
  end

  def by_day = (@by_day ||= checks.group_by { _1.checked_at.utc.to_date })

  def backed_up = (@backed_up ||= checks.filter_map { _1.last_backup_at&.utc&.to_date }.to_set)
end

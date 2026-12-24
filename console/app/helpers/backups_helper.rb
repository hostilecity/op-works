# The Backups card's results (P5-RUNS, FR-5.4): a backup check's state as a status level.
module BackupsHelper
  KINDS = { "ok" => :ok, "waiting" => :warn, "problem" => :fail, "failed" => :fail }.freeze
  NIGHTS = 14

  # What the last check of each of the last two weeks' days (UTC) found, oldest first, for nights: :ok, :bad, or nil where
  # nothing was checked or no backup was due yet. nil when no day has anything to say.
  def backup_nights(instance, now: Time.current)
    today = now.utc.to_date
    days = BackupCheck.where(tenant: instance.tenant, name: instance.name, kind: "status", checked_at: (today - (NIGHTS - 1)).in_time_zone("UTC")..)
                      .order(:checked_at, :id).pluck(:checked_at, :state).to_h { |at, state| [ at.utc.to_date, state ] }
    found = (NIGHTS - 1).downto(0).map { |ago| { "ok" => :ok, "problem" => :bad, "failed" => :bad }[days[today - ago]] }
    found if found.any?
  end

  def backup_nights_words(nights)
    bad = nights.count(:bad)
    "The last #{NIGHTS} days' checks: #{nights.count(:ok)} fine, #{bad} with a problem"
  end
end

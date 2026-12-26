# When a backup policy's inputs run (LOCAL-TIME, FR-5.1; owner, 2026-12-26): at their time in their zone all year, and once,
# an hour later, on the night when the clocks skip it. The instance's timers say the same (ansible/filter_plugins/backup_schedule.py).
# Inputs with no zone are from before schedules had one, or were given UTC: they run at that time in UTC.
class BackupSchedule
  def initialize(inputs)
    @inputs = inputs
  end

  # The zone as a services file holds it: nothing for UTC, so a file from before is as it was.
  def self.zone_input(zone) = zone.blank? || zone == TimeZones::UTC ? {} : { "zone" => zone }

  # Whether main's backup role takes a zone yet: the console can be newer than the catalog its last plan recorded.
  def self.zoned?
    StoredCatalog.catalog&.entries&.dig(ServicesRequest::BACKUP_ROLE)&.inputs.to_h.key?("zone")
  rescue ServiceCatalog::Invalid
    false
  end

  def zone_name = @inputs["zone"].presence || TimeZones::UTC

  def zone = TimeZones[zone_name] || TimeZones[TimeZones::UTC]

  # "02:00" to someone in its zone, else whose time it is.
  def words = zone_name == Current.zone.name && zone_name != TimeZones::UTC ? @inputs["at"].to_s : named

  # The same for anyone: "02:00 UTC", "02:00 New York time".
  def named = "#{@inputs['at']} #{zone_name == TimeZones::UTC ? 'UTC' : "#{TimeZones.label(zone_name)} time"}"

  def next_at(now: Time.current)
    day = now.in_time_zone(zone).to_date
    day += 1 until due?(day) && at_on(day) > now
    at_on(day)
  end

  # The latest run due by then, or nil when the inputs don't say when.
  def last_due(by)
    return if @inputs["at"].blank?

    day = by.in_time_zone(zone).to_date
    day -= 1 until due?(day) && at_on(day) <= by
    at_on(day)
  end

  # What runs then: "Full", "Differential" or "pg_dump".
  def kind_at(time)
    return "pg_dump" unless pgbackrest?

    time.in_time_zone(zone).sunday? ? "Full" : "Differential"
  end

  private

  def pgbackrest? = @inputs["method"] == "pgbackrest"

  def due?(day)
    return true if pgbackrest?

    case @inputs["interval"]
    when "weekly" then day.sunday?
    when "monthly" then day.day == 1
    else true
    end
  end

  # A time the clocks skip is taken as an hour later, and of one they repeat the first, as systemd does.
  def at_on(day)
    hour, minute = @inputs["at"].to_s.split(":").map(&:to_i)
    zone.local(day.year, day.month, day.day, hour.to_i, minute.to_i)
  end
end

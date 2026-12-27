# The moment a restore goes back to, as typed (LOCAL-TIME, FR-5.4): in the zone of whoever types it, or in UTC with "UTC"
# after it. The run has it in UTC. A time that the clocks skip, or that comes twice, isn't one moment, so it is refused.
class RestoreTime
  Refused = Class.new(StandardError)
  TYPED = /\A\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\z/

  # What isn't a time goes on as typed, for the run's own check to refuse.
  def self.utc(typed, zone)
    typed = typed.to_s.strip
    return typed.delete_suffix("UTC").strip.presence if typed.end_with?("UTC") || !typed.match?(TYPED) || zone.name == TimeZones::UTC

    local = DateTime.strptime(typed, "%Y-%m-%d %H:%M:%S").to_time.utc
    found = zone.tzinfo.periods_for_local(local).map { local - _1.observed_utc_offset }
    raise Refused, "time #{typed} #{found.empty? ? 'was skipped by' : 'came twice as'} the clocks changed: type it in UTC, with UTC after it" unless found.one?

    found.sole.utc.strftime("%Y-%m-%d %H:%M:%S")
  rescue Date::Error
    typed
  end
end

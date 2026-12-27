# The one way to write a time on a screen (LOCAL-TIME, FR-S.6; owner, 2026-12-26): in the zone of whoever is looking, in a
# <time> that keeps the exact UTC time for a script, a screen reader and the pointer. In UTC it says so, as a time without
# a zone's name is the reader's own. Logs, files and what a job writes down stay in UTC.
module LocalTimeHelper
  # as: :moment "26 Dec 09:12"; :weekday "Sat 26 Dec 09:12"; :near "today 09:12", else with its weekday; :clock "09:12";
  # :day "Saturday, 26 December".
  def local_time(time, as = :moment, capital: false)
    return if time.nil?

    words = local_time_words(time.in_time_zone(Current.zone), as)
    tag.time(capital ? words.upcase_first : words, datetime: time.utc.iso8601, title: time.utc.strftime("%-d %b %H:%M UTC"))
  end

  private

  def local_time_words(at, as)
    return at.strftime("%A, %-d %B") if as == :day

    near = { -1 => "yesterday", 0 => "today", 1 => "tomorrow" }[(at.to_date - Time.current.in_time_zone(at.time_zone).to_date).to_i] if as == :near
    day = near || { moment: at.strftime("%-d %b"), clock: nil }.fetch(as) { at.strftime("%a %-d %b") }
    [ day, at.strftime("%H:%M"), ("UTC" if at.time_zone.name == TimeZones::UTC) ].compact.join(" ")
  end
end

# The UTC times in a sentence that a job or a model wrote (LOCAL-TIME), for a page or a mail that says them in someone's
# zone: "2026-12-07 02:00:05 UTC", or "7 Dec 02:00 UTC".
module WrittenTimes
  PATTERN = /\b(?:\d{4}-\d{2}-\d{2} \d{2}:\d{2}(?::\d{2})?|\d{1,2} (?:#{Date::ABBR_MONTHNAMES.compact.join('|')}) \d{2}:\d{2}) UTC\b/

  module_function

  # The time, or nil for one that isn't. One without its year is of the year that brings it nearest to now.
  def parse(words)
    utc = Time.find_zone(TimeZones::UTC)
    words = words.delete_suffix(" UTC")
    return read(utc, words, words.count(":") == 2 ? "%Y-%m-%d %H:%M:%S" : "%Y-%m-%d %H:%M") if words.match?(/\A\d{4}-/)

    (-1..1).filter_map { read(utc, "#{Time.current.utc.year + _1} #{words}", "%Y %d %b %H:%M") }.min_by { (_1 - Time.current).abs }
  end

  def read(zone, words, format)
    time = zone.strptime(words, format)
    time if time.strftime(format.sub("%d %b", "%-d %b")) == words # a day the month hasn't got
  rescue ArgumentError
    nil
  end
end

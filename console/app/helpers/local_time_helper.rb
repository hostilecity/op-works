# The one way to write a time on a screen (LOCAL-TIME, FR-S.6; owner, 2026-12-26): in the zone of whoever is looking, in a
# <time> that keeps the exact UTC time for a script, a screen reader and the pointer. In UTC it says so, as a time without
# a zone's name is the reader's own. Logs, files and what a job writes down stay in UTC; what a job wrote in a sentence that
# a page shows goes through with_local_times. spec/system/accessibility_spec.rb fails for a screen that writes one otherwise.
module LocalTimeHelper
  UTC_WORDS = "%-d %b %H:%M UTC".freeze

  # as: :moment "26 Dec 09:12"; :weekday "Sat 26 Dec 09:12"; :near "today 09:12", else with its weekday; :clock "09:12";
  # :seconds "09:12:05"; :exact "26 Dec 2026 09:12:05"; :day "Saturday, 26 December"; :date "26 Dec"; :full_date "26 Dec 2026".
  def local_time(time, as = :moment, capital: false)
    return if time.nil?

    words = local_time_words(time, as)
    time_element(time, capital ? words.upcase_first : words, exact: as.in?(%i[seconds exact]))
  end

  # The same as text alone, for an answer that isn't a page.
  def local_time_words(time, as = :moment)
    at = local(time)
    case as
    when :day then at.strftime("%A, %-d %B")
    when :date then at.strftime("%-d %b")
    when :full_date then at.strftime("%-d %b %Y")
    else
      near = { 1 => "yesterday", 0 => "today", -1 => "tomorrow" }[days_ago(time)] if as == :near
      day = near || { moment: at.strftime("%-d %b"), clock: nil, seconds: nil, exact: at.strftime("%-d %b %Y") }.fetch(as) { at.strftime("%a %-d %b") }
      [ day, at.strftime(as.in?(%i[seconds exact]) ? "%H:%M:%S" : "%H:%M"), zone_mark ].compact.join(" ")
    end
  end

  # Other words for a time, with the exact one kept: "Yesterday", "5 minutes ago".
  # exact: with its year and seconds.
  def time_element(time, words, exact: false)
    tag.time(words, datetime: time.utc.iso8601, title: time.utc.strftime(exact ? "%-d %b %Y %H:%M:%S UTC" : UTC_WORDS))
  end

  # A time as "N ago", easy to read at a glance.
  def time_ago(time) = time_element(time, "#{time_ago_in_words(time)} ago")

  def local(time) = time.in_time_zone(Current.zone)

  # How many of the reader's days ago it was: 0 today, 1 yesterday.
  def days_ago(time) = (local(Time.current).to_date - local(time).to_date).to_i

  # A schedule's own time, which is whose it says: "03:00 UTC".
  def schedule_time(words) = tag.span(words, data: { schedule: true })

  # A sentence with times in it, or any other element: with_times("ready since %s", local_time(at)). What isn't safe is escaped.
  def with_times(words, *) = words.html_safe % [ * ]

  # A job's or a model's sentence with its UTC times in the reader's zone. One made here already has them.
  def with_local_times(text)
    return text if text.nil? || text.html_safe? || !text.match?(WrittenTimes::PATTERN)

    found = text.scan(WrittenTimes::PATTERN).map { local_time(WrittenTimes.parse(_1)) || _1 }
    safe_join(text.split(WrittenTimes::PATTERN, -1).zip(found).flatten.compact)
  end

  private

  def zone_mark = ("UTC" if Current.zone.name == TimeZones::UTC)
end

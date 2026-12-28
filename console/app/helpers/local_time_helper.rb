# The one way to write a time on a screen (LOCAL-TIME, FR-S.6; owner, 2026-12-26): in the zone of whoever is looking, in a
# <time> that keeps the exact UTC time for a script, a screen reader and the pointer. In UTC it says so, as a time without
# a zone's name is the reader's own. Logs, files and what a job writes down stay in UTC; what a job wrote in a sentence that
# a page shows goes through with_local_times. spec/system/accessibility_spec.rb fails for a screen that writes one otherwise.
module LocalTimeHelper
  UTC_WORDS = "%-d %b %H:%M UTC".freeze

  # What a time is written as: its hour, and what goes before it. Then the days and months, which have none.
  HOURS = { moment: "%-d %b", weekday: "%a %-d %b", near: "%a %-d %b", clock: nil, seconds: nil, stamp: "%-d %b", exact: "%-d %b %Y" }.freeze
  DAYS = { day: "%A, %-d %B", date: "%-d %b", full_date: "%-d %b %Y", weekday_name: "%A", day_month: "%-d %B", dated: "%-d %B %Y", month: "%B %Y", iso: "%Y-%m-%d" }.freeze
  WITH_SECONDS = %i[seconds stamp exact].freeze

  # as: :moment "26 Dec 09:12"; :weekday "Sat 26 Dec 09:12"; :near "today 09:12", else with its weekday; :clock "09:12";
  # :seconds "09:12:05"; :stamp "26 Dec 09:12:05"; :exact "26 Dec 2026 09:12:05"; :day "Saturday, 26 December"; :date
  # "26 Dec"; :full_date "26 Dec 2026"; and the rest of DAYS.
  def local_time(time, as = :moment, capital: false)
    return if time.nil?

    words = local_time_words(time, as)
    time_element(time, capital ? words.upcase_first : words, exact: as.in?(WITH_SECONDS))
  end

  # The same as text alone, for an answer that isn't a page, and for a day or month in a sentence.
  def local_time_words(time, as = :moment, zone: Current.zone)
    at = time.in_time_zone(zone)
    return at.strftime(DAYS.fetch(as)) if DAYS.key?(as)

    near = { 1 => "yesterday", 0 => "today", -1 => "tomorrow" }[days_ago(time)] if as == :near
    day = near || HOURS.fetch(as)&.then { at.strftime(_1) }
    [ day, at.strftime(as.in?(WITH_SECONDS) ? "%H:%M:%S" : "%H:%M"), ("UTC" if zone.name == TimeZones::UTC) ].compact.join(" ")
  end

  # A moment that something is done to, so nobody takes it for another: with its zone's name, and in UTC beside it. zone:
  # the one it was typed in, else the reader's.
  def exact_moment(time, zone: Current.zone)
    words = exact_moment_words(time, zone:)
    return time_element(time, words, exact: true) if zone.name == TimeZones::UTC

    there, utc = words.match(/\A(.+) \((.+)\)\z/).captures
    safe_join([ time_element(time, there, exact: true), " (", time_element(time, utc, exact: true), ")" ])
  end

  # The same as text alone: "26 Dec 2026 03:00:00 New York time (26 Dec 2026 08:00:00 UTC)".
  def exact_moment_words(time, zone: Current.zone)
    utc = local_time_words(time, :exact, zone: TimeZones[TimeZones::UTC])
    zone.name == TimeZones::UTC ? utc : "#{local_time_words(time, :exact, zone:)} #{TimeZones.label(zone.name)} time (#{utc})"
  end

  # Other words for a time, with the exact one kept: "Yesterday", "5 minutes ago".
  # exact: with its year and seconds.
  def time_element(time, words, exact: false)
    tag.time(words, datetime: time.utc.iso8601, title: time.utc.strftime(exact ? "%-d %b %Y %H:%M:%S UTC" : UTC_WORDS))
  end

  # A time as "N ago", easy to read at a glance.
  def time_ago(time) = time_element(time, "#{time_ago_in_words(time)} ago")

  # How old what a page shows is, the same everywhere: "Read 4 minutes ago", its age leading to the run that read it. late:
  # it should have been read again since.
  def read_line(time, run: nil, late: false, id: nil)
    ago = time_ago(time)
    ago = link_to(ago, run_path(run), id:, class: "lk") if run
    tag.span(safe_join([ "Read ", ago ]), class: ("late" if late))
  end

  # How long something took or has gone on: "40 s", "6 min 20 s", "12 min", "2 h 5 min".
  def duration_words(seconds)
    seconds = seconds.to_i
    return "#{seconds} s" if seconds < 60

    minutes, rest = seconds.divmod(60)
    return "#{minutes} min#{" #{rest} s" if rest.positive? && minutes < 10}" if minutes < 60

    hours, minutes = minutes.divmod(60)
    "#{hours} h#{" #{minutes} min" if minutes.positive?}"
  end

  def local(time) = time.in_time_zone(Current.zone)

  # How many of the reader's days ago it was: 0 today, 1 yesterday.
  def days_ago(time) = (local(Time.current).to_date - local(time).to_date).to_i

  # A schedule's own time, which is whose it says: "03:00 UTC".
  def schedule_time(words) = tag.span(words, data: { schedule: true })

  # A sentence with times in it, or any other element: with_times("ready since %s", local_time(at)). What isn't safe is escaped.
  def with_times(words, *) = words.html_safe % [ * ]

  # A job's or a model's sentence with its UTC times in the reader's zone, to the second where it had them. One made here
  # already has them. exact: each as exact_moment.
  def with_local_times(text, exact: false)
    return text if text.nil? || text.html_safe? || !text.match?(WrittenTimes::PATTERN)

    found = text.scan(WrittenTimes::PATTERN).map { |words| written_time(words, exact:) || words }
    safe_join(text.split(WrittenTimes::PATTERN, -1).zip(found).flatten.compact)
  end

  # A sentence cut to so many characters, never in the middle of a time, which would lose whose it is.
  def cut_sentence(text, length)
    text = text.to_s
    return text if text.length <= length

    keep = length - 3
    text.to_enum(:scan, WrittenTimes::PATTERN).each { Regexp.last_match.then { |time| keep = time.begin(0) if time.begin(0) < keep && time.end(0) > keep } }
    "#{text[0, keep].rstrip}..."
  end

  private

  def written_time(words, exact:)
    time = WrittenTimes.parse(words) or return
    exact ? exact_moment(time) : local_time(time, words.count(":") == 2 ? :stamp : :moment)
  end
end

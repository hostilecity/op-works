# The moment a restore goes back to (LOCAL-TIME, FR-5.4). It is typed once, in the zone that its form showed, which the form
# sends with it, or in UTC with "UTC" after it. From then on it is that moment (exact), and its digits are never read again.
# A time that the clocks skip, or that comes twice, isn't one moment, so it is refused.
class RestoreTime
  Refused = Class.new(StandardError)
  FORMAT = "%Y-%m-%d %H:%M:%S".freeze
  EXACT = "%Y-%m-%dT%H:%M:%SZ".freeze
  DIGITS = /\A(\d{4}-\d{2}-\d{2})[ T]((?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d)\z/
  UTC_ENDS = /(?:(?<=\d)Z|\s*UTC)\z/

  class << self
    # The time, or nil for none. zone: the name of the one its form showed.
    def read(typed, zone)
      typed = typed.to_s.strip
      return if typed.empty?

      in_utc = typed.match?(UTC_ENDS)
      digits = digits_of(typed.sub(UTC_ENDS, "")) or raise Refused, "the time must be as YYYY-MM-DD HH:MM:SS"
      return digits if in_utc

      zone = TimeZones[zone] or raise Refused, "the page didn't say which time zone the time is in. Type it again"
      moment(digits, zone) || raise(Refused, "#{digits.strftime(FORMAT)} #{moments(digits, zone).empty? ? "didn't come" : 'came twice'} in #{TimeZones.label(zone.name)}, as the clocks changed. Type it in UTC, with UTC after it")
    end

    # A moment that a page carries, or nil.
    def exact(text)
      read(text, nil) if text.to_s.match?(/\A\S+Z\z/)
    rescue Refused
      nil
    end

    def exact_text(time) = time.utc.strftime(EXACT)

    # What the form's field has for a moment, in a zone: its digits there, or in UTC where they would be read as none or two.
    def field(time, zone)
      digits = time.in_time_zone(zone).strftime(FORMAT)
      moment(digits_of(digits), zone) ? digits : "#{time.utc.strftime(FORMAT)} UTC"
    end

    private

    # As if they were UTC's.
    def digits_of(text)
      date, clock = text.match(DIGITS)&.captures
      Time.find_zone("UTC").strptime("#{Date.strptime(date, '%Y-%m-%d')} #{clock}", FORMAT) if date
    rescue Date::Error
      nil
    end

    def moments(digits, zone) = zone.tzinfo.periods_for_local(digits.utc).map { digits - _1.observed_utc_offset }

    def moment(digits, zone) = moments(digits, zone).then { |found| found.first if found.one? }
  end
end

# The mail for an alert (Alerts). Plain text, with a link back to the console. Its times are in the zone of whoever it goes to
# (LOCAL-TIME), or, for an address that signs in as nobody, the one zone everybody here has. Each has UTC after it, as a
# mail has nothing to point at.
class AlertMailer < ApplicationMailer
  def alert(to:, subject:, body:)
    zone = TimeZones[zone_name(to)]
    @body = body.gsub(WrittenTimes::PATTERN) { in_zone(_1, zone) }
    mail(to:, subject: "[Homelab Cloud] #{subject}")
  end

  private

  def zone_name(to)
    zones = Operator.where.not(time_zone: nil).distinct.pluck(:time_zone)
    Operator.latest_for_email(to)&.time_zone || (zones.first if zones.one?)
  end

  def in_zone(words, zone)
    time = WrittenTimes.parse(words)
    return words if time.nil? || zone.nil? || zone.name == TimeZones::UTC

    "#{time.in_time_zone(zone).strftime(words.count(':') == 2 ? '%-d %b %H:%M:%S' : '%-d %b %H:%M')} #{TimeZones.label(zone.name)} time (#{words})"
  end
end

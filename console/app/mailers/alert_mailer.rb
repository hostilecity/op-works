# The mail for an alert (Alerts). Plain text, with a link back to the console. Its times are in the zone of whoever it goes to
# (LOCAL-TIME), each with UTC after it, as a mail has nothing to point at.
class AlertMailer < ApplicationMailer
  def alert(to:, subject:, body:)
    @body = body.gsub(WrittenTimes::PATTERN) { in_zone(_1, Operator.latest_for_email(to)&.zone) }
    mail(to:, subject: "[Homelab Cloud] #{subject}")
  end

  private

  def in_zone(words, zone)
    time = WrittenTimes.parse(words)
    return words if time.nil? || zone.nil? || zone.name == TimeZones::UTC

    "#{time.in_time_zone(zone).strftime('%-d %b %H:%M')} #{TimeZones.label(zone.name)} time (#{words})"
  end
end

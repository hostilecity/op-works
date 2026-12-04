# Alerts to one channel (NFR-3; FR-S notes: email through SES to start). An alert is emailed when first raised and
# again every REPEAT_AFTER while it holds; when it clears, one more mail says so. Without ALERT_EMAIL or SMTP settings
# it reaches the log only. Sent from the worker (Alerts::CheckJob), which alone has the SMTP password.
module Alerts
  REPEAT_AFTER = 1.day

  module_function

  # Raises (or keeps raising) the alert with this key. Returns whether a mail went out.
  def raise!(key:, subject:, body:, now: Time.current)
    alert = Alert.find_or_initialize_by(key:)
    reopened = alert.new_record? || !alert.open?
    alert.assign_attributes(subject:, resolved_at: nil)
    alert.first_raised_at = now if reopened
    due = reopened || alert.last_sent_at.nil? || alert.last_sent_at <= now - REPEAT_AFTER
    alert.last_sent_at = now if due
    alert.save!
    deliver(subject:, body:) if due
    due
  end

  # Clears the alert with this key, if raised. Returns whether it was open.
  def resolve!(key:, body:, now: Time.current)
    alert = Alert.open.find_by(key:) or return false

    alert.update!(resolved_at: now)
    deliver(subject: "Resolved: #{alert.subject}", body:)
    true
  end

  def deliver(subject:, body:)
    Rails.logger.warn("[alert] #{subject}")
    to = ENV["ALERT_EMAIL"].presence or return

    AlertMailer.alert(to:, subject:, body:).deliver_now
  rescue Net::SMTPError, IOError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => e
    Rails.logger.error("[alert] couldn't send #{subject.inspect}: #{e.class}")
  end
end

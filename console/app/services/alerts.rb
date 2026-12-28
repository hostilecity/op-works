# Alerts to one channel (NFR-3: email through SES to start). An alert is emailed when first raised and again every
# REPEAT_AFTER while it holds; when it clears, one more mail says so. Without ALERT_EMAIL it reaches the log only. Sent
# from the worker (Alerts::CheckJob), which alone has the SMTP password.
#
# A mail counts as sent only once delivery succeeds, so a failed send is tried again at the next check rather than
# silenced for a day; a delivery error is logged by its class and never stops the other checks (review R74-6).
module Alerts
  REPEAT_AFTER = 1.day

  module_function

  # Raises (or keeps raising) the alert with this key. Returns whether a mail went out.
  def raise!(key:, subject:, body:, now: Time.current)
    alert = Alert.find_or_initialize_by(key:)
    reopened = alert.new_record? || !alert.open?
    alert.assign_attributes(subject:, resolved_at: nil)
    alert.first_raised_at = now if reopened
    alert.last_sent_at = nil if reopened
    due = alert.last_sent_at.nil? || alert.last_sent_at <= now - REPEAT_AFTER
    sent = due && deliver(subject:, body:, path: path(key))
    alert.last_sent_at = now if sent
    alert.save!
    sent
  end

  # An instance's open alerts under its new name (INSTANCE-RENAME), so that none clears and comes back as another. The keys
  # are Alerts::CheckJob's.
  def rename!(from, to)
    keyed = [ "backups.#{from}", "restore_test.#{from}" ]
    Alert.open.where(key: keyed).or(Alert.open.where("key LIKE ?", "sizes.#{Alert.sanitize_sql_like(from)}.%")).find_each do |alert|
      key = alert.key.sub(".#{from}", ".#{to}")
      Alert.where(key:).delete_all # one of an earlier instance's of that name, long cleared
      alert.update!(key:, subject: alert.subject.sub(/\A#{Regexp.escape(from)}:/, "#{to}:"))
    end
  end

  # Clears the alert with this key, if raised. Returns whether it was open.
  def resolve!(key:, body:, now: Time.current)
    alert = Alert.open.find_by(key:) or return false

    alert.update!(resolved_at: now)
    deliver(subject: "Resolved: #{alert.subject}", body:, path: path(key))
    true
  end

  # Where in the console an alert is dealt with, by its key (Alerts::CheckJob), or the Overview once that is gone.
  def path(key)
    kind, name = key.split(".", 3)
    routes = Rails.application.routes.url_helpers
    case kind
    when "integration" then routes.edit_integration_path(name)
    when "images" then (gated = Image.gated(name) if key.end_with?(".gate_failed")) ? routes.image_path(gated) : routes.images_path
    when "sizes", "backups", "restore_test"
      instance = Instance.current.find_by(name:) or return routes.root_path
      kind == "sizes" ? routes.instance_path(instance, tab: "disks") : routes.instance_path(instance, tab: "postgres", anchor: "backups")
    else routes.root_path
    end
  end

  # A day as its reader has it, in the mail's subject and its text.
  def day(time) = time&.in_time_zone(AlertMailer.zone(ENV["ALERT_EMAIL"].to_s) || "UTC")&.strftime("%-d %b %Y")

  # True once the alert has reached its channel: the mail, or the log when no ALERT_EMAIL is set.
  def deliver(subject:, body:, path: "/")
    Rails.logger.warn("[alert] #{subject}")
    to = ENV["ALERT_EMAIL"].presence or return true

    AlertMailer.alert(to:, subject:, body:, path:).deliver_now
    true
  rescue StandardError => e
    Rails.logger.error("[alert] couldn't send #{subject.inspect}: #{e.class}")
    Rails.error.report(e, handled: true, source: "alerts")
    false
  end
end

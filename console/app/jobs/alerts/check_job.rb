module Alerts
  # Every 15 minutes on the worker (config/recurring.yml): raises or clears the alerts for what the console can see
  # today. Integrations: a failed connection test, a credential close to its expiry, and one due for rotation (FR-S.5).
  # Builds, backups and drift add theirs in their phases.
  class CheckJob < ApplicationJob
    queue_as :default

    def perform(now: Time.current)
      Integration.where.not(credential_box: nil).includes(:last_check_run).find_each { check_integration(_1, now) }
    end

    private

    def check_integration(integration, now)
      state = integration.status(now:)
      link = "Settings, Integrations, #{integration.label}"
      toggle("integration.#{integration.provider}.failed", state == :failed, now:,
             subject: "#{integration.label}: its connection test failed",
             body: "#{failures(integration)}\n\nSee #{link}.")
      toggle("integration.#{integration.provider}.expiring", state == :expiring, now:,
             subject: "#{integration.label}: its credential expires #{integration.credential_expires_at&.utc&.to_date&.iso8601}",
             body: "Replace the credential before it expires, in #{link}.")
      toggle("integration.#{integration.provider}.rotate", integration.rotate?(now:), now:,
             subject: "#{integration.label}: its credential is due for rotation",
             body: "It was saved more than #{Integration::ROTATE_AFTER.in_days.to_i} days ago. Replace it in #{link}.")
    end

    def toggle(key, raised, subject:, body:, now:)
      raised ? Alerts.raise!(key:, subject:, body:, now:) : Alerts.resolve!(key:, body: "#{subject.split(':').first} is fine again.", now:)
    end

    def failures(integration)
      integration.check_results.reject { _1["ok"] }.map { "- #{_1['text']}" }.join("\n").presence || "The test ended without a result."
    end
  end
end

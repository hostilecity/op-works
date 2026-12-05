module Alerts
  # Every 15 minutes on the worker (config/recurring.yml): raises or clears the alerts for what the console can see
  # today. Integrations: a failed connection test, a credential close to its expiry, and one due for rotation (FR-S.5).
  # Images: no image built for more than a week (P3-BUILD). Backups and drift add theirs in their phases.
  class CheckJob < ApplicationJob
    queue_as :default

    def perform(now: Time.current)
      Integration.where.not(credential_box: nil).includes(:last_check_run).find_each { check_integration(_1, now) }
      check_images(now)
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

    # The weekly build missed or failed: counted from the last image built, or, before the first, from the first build
    # started. Nothing before any build has started, so deploying this doesn't alert before the first Sunday (R93-6).
    def check_images(now)
      since = Image.last_built_at || Run.where(job_type: "image_build").minimum(:created_at)
      last = Image.newest_first.first
      toggle("images.overdue", since.present? && since < now - Image::OVERDUE_AFTER, now:,
             subject: "Images: none built since #{since&.utc&.to_date&.iso8601}",
             body: "The weekly build is due every Sunday at 03:00 UTC. #{last ? "The last build, #{last.version}, #{last.failed? ? "failed: #{last.failure}" : last.state}." : 'No build has run yet.'}\n\nSee Images.")
    end

    def toggle(key, raised, subject:, body:, now:)
      raised ? Alerts.raise!(key:, subject:, body:, now:) : Alerts.resolve!(key:, body: "#{subject.split(':').first} is fine again.", now:)
    end

    def failures(integration)
      integration.check_results.reject { _1["ok"] }.map { "- #{_1['text']}" }.join("\n").presence || "The test ended without a result."
    end
  end
end

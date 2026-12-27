module Alerts
  # Every 15 minutes on the worker (config/recurring.yml): raises or clears the alerts for what the console can see
  # today. Integrations: a failed connection test, a credential close to its expiry, and one due for rotation (FR-S.5).
  # Images: no image built for more than a week (P3-BUILD), and the last build failing a gate (P3-GATES, AC-3.2).
  # Backups and drift add theirs in their phases.
  class CheckJob < ApplicationJob
    queue_as :default

    def perform(now: Time.current)
      Integration.where.not(credential_box: nil).includes(:last_check_run).find_each { check_integration(_1, now) }
      check_images(now)
      check_sizes(now)
      check_backups(now)
    end

    private

    def check_integration(integration, now)
      state = integration.last_result(now:)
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

    # Per image family (ADR 0020): the weekly build missed or failed, counted from the family's last image built, or,
    # before its first, from its first build started. Nothing before a family's first build has started, so enabling one
    # doesn't alert before its first Sunday (R93-6). A disabled family's alerts resolve.
    def check_images(now) = ImageFamilies.all.each_value { check_family(_1, now) }

    def check_family(family, now)
      images = Image.of_family(family.key).newest_first
      since = Image.last_built_at(family.key) || Run.where(job_type: "image_build").where("parameters ->> 'image' = ?", family.key).minimum(:created_at)
      last = images.first
      gated = images.where.not(state: "building").where.not(gates: {}).first # the last build that reached its test boot (R108-8)
      toggle("images.#{family.key}.gate_failed", family.enabled? && gated&.failed_gate.present?, now:,
             subject: "Images: #{gated&.version || family.label} failed the #{gated&.failed_gate_label} gate",
             body: "#{gated&.failure}\n\nIt didn't become an image to promote, and #{family.label}'s default is unchanged (AC-3.2). See Images.")
      toggle("images.#{family.key}.overdue", family.enabled? && since.present? && since < now - Image::OVERDUE_AFTER, now:,
             subject: "Images: no #{family.label} image built since #{since&.utc&.to_date&.iso8601}",
             body: "The weekly build is due every Sunday at 03:00 UTC. #{last ? "The last build, #{last.version}, #{last.failed? ? "failed: #{last.failure}" : last.state}." : 'No build has run yet.'}\n\nSee Images.")
    end

    # A filesystem expected to fill within 30 days at its 90-day rate (P5-SIZES, AC-5.4). One alert per filesystem; one
    # that stops filling, or whose instance is gone, is resolved.
    def check_sizes(now)
      # Keyed by the VM's name alone: VM names are unique across tenants (ADR 0023 point 8), and a key that named the tenant
      # would change when the VM moves out of a legacy tenant (TENANT-RENAME).
      raised = SizeSample.filling(now:).map do |tenant, name, fs|
        key = "sizes.#{name}.#{Digest::SHA256.hexdigest(fs.subject).first(16)}" # a long or dotted mount can't collide (R157-10)
        Alerts.raise!(key:, now:, subject: "#{name}: #{fs.subject} fills by about #{fs.full_at.utc.to_date.iso8601}",
                      body: "#{fs.subject} on #{name} (#{Tenants::Roots.label(tenant)}) holds #{fs.latest.bytes} of #{fs.latest.capacity} bytes and grew #{fs.change} bytes " \
                            "in the last #{fs.days.round} days. At that rate it is full by #{fs.full_at.utc.to_date.iso8601}. Grow the disk or clear space. See the Disks tab on #{name}'s page.")
        key
      end
      # One stopped from the console isn't measured: what was known of its disks stands.
      stopped = Instance.current.stopped_here.pluck(:name)
      Alert.open.where("key LIKE 'sizes.%'").where.not(key: raised).reject { stopped.include?(_1.key.split(".")[1]) }.each do |alert|
        Alerts.resolve!(key: alert.key, body: "#{alert.subject.split(':').first} is no longer expected to fill within 30 days.", now:)
      end
    end

    # Each instance with a backup policy on main (P5-RUNS, FR-5.4, AC-5.3): its latest backup check found a problem or
    # couldn't run, or its latest restore test failed. An instance that loses its policy, or goes, is resolved.
    def check_backups(now)
      raised = []
      InstanceService.where(state: "generated").where("services ? 'backup_agent'").pluck(:tenant, :name).each do |tenant, name|
        next unless (instance = Instance.current.find_by(tenant:, name:))

        status = BackupCheck.latest(tenant, name, "status")
        if status&.overtaken?(instance)
          Alerts.resolve!(key: "backups.#{name}", body: "#{name} #{instance.running? ? 'was started' : 'is stopped'}. Its backups are checked again once it has run for #{BackupDeadline::MARGIN.inspect}.", now:)
        elsif status && status.state.in?(%w[problem failed])
          raised << key = "backups.#{name}"
          Alerts.raise!(key:, now:, subject: "#{name}: backups need attention", body: "#{status.summary}\n\n#{status.problems.map { "- #{_1}" }.join("\n")}\n\nSee #{name}'s Backups card.".squeeze("\n"))
        end
        test = BackupCheck.latest(tenant, name, "restore_test")
        next unless test&.state == "failed"

        raised << key = "restore_test.#{name}"
        Alerts.raise!(key:, now:, subject: "#{name}: its restore test failed", body: "#{test.summary}\n\nSee the run's log from #{name}'s Backups card.")
      end
      Alert.open.where("key LIKE 'backups.%' OR key LIKE 'restore_test.%'").where.not(key: raised).find_each do |alert|
        Alerts.resolve!(key: alert.key, body: "#{alert.subject.split(':').first}'s backups are fine again.", now:)
      end
    end

    def toggle(key, raised, subject:, body:, now:)
      raised ? Alerts.raise!(key:, subject:, body:, now:) : Alerts.resolve!(key:, body: "#{subject.split(':').first} is fine again.", now:)
    end

    def failures(integration)
      integration.check_results.reject { _1["ok"] || _1["optional"] }.map { "- #{_1['text']}" }.join("\n").presence || "The test ended without a result."
    end
  end
end

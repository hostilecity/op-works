# How the audit log shows an event's details (mockup audit.html): before and after values, facts, and secrets by name.
module AuditHelper
  # Actions whose reason is a refusal, shown in red. Elsewhere a reason is just a fact.
  REFUSALS = [ Audit::Actions::SECOND_FACTOR_STEP_UP_FAILED ].freeze
  REASONS = { "wrong" => "Wrong code", "reused" => "Code already used", "locked" => "Approvals locked" }.freeze

  # The audit log's address with these filters. Built as a plain query string: Rails' URL helpers treat a parameter
  # called action as the route's action, and the action filter has that name.
  def audit_log_query_path(params)
    query = params.compact_blank.to_h { |key, value| [ key.to_s, value.to_s ] }
    query.empty? ? audit_log_path : "#{audit_log_path}?#{query.to_query}"
  end

  # Who it was when it happened (actor_label), not who they are now.
  def audit_actor(event) = event.actor_label

  # The four projects that became legacy tenants (TENANT-RENAME). An entry recorded before that names one plainly: its
  # target label ("lb (platform)", "Plan #12 · fleet") and a project in its details show as the legacy tenant, tagged.
  # Nothing recorded is changed (FR-S.4): this is only how the page reads it.
  LEGACY_PROJECTS = %w[homealert fleet shadetree platform].freeze
  LEGACY_LABEL = /\A(?<before>.*?)(?<open> \(| · )(?<name>#{LEGACY_PROJECTS.join('|')})(?<close>\)?)\z/

  # When the projects became tenants: the tenants.renamed event's time, or nil when there's none (a console set up after).
  def audit_renamed_at
    return @audit_renamed_at if defined?(@audit_renamed_at)

    @audit_renamed_at = AuditEvent.where(action: Audit::Actions::TENANTS_RENAMED).minimum(:occurred_at)
  end

  def audit_before_rename?(event) = audit_renamed_at.present? && event.occurred_at < audit_renamed_at

  # The target as recorded, its plain project name shown as the legacy tenant when the entry is from before the rename.
  def audit_target(event)
    label = event.target_label
    return label || "—" unless label && audit_before_rename?(event) && (match = LEGACY_LABEL.match(label))

    safe_join([ match[:before], match[:open], tenant_label("legacy/#{match[:name]}"), match[:close] ])
  end

  # One line of parts joined by " · ".
  def audit_details(event)
    changes = event.changeset.dup
    parts = []
    if changes.key?("purpose")
      recorded = changes.delete("purpose")
      purpose = SecondFactors::PURPOSES.fetch(recorded, recorded) # a purpose no longer known is shown as recorded
    end
    reason = changes.delete("reason") if REFUSALS.include?(event.action)
    parts << status(:fail, REASONS.fetch(reason, reason.to_s.humanize)) if reason
    parts << (event.action == Audit::Actions::SECOND_FACTOR_STEP_UP_PASSED ? status(:ok, "For #{purpose}") : "for #{purpose}") if purpose
    changes.each { |key, value| parts << (key == "project" && audit_before_rename?(event) && LEGACY_PROJECTS.include?(value) ? safe_join([ "tenant: ", tenant_label("legacy/#{value}") ]) : audit_change(key, value)) }
    if event.secrets_changed.any?
      parts << safe_join([ "secrets changed: ", safe_join(event.secrets_changed.map { |name| tag.span(name, class: "chip") }, " ") ])
    end
    safe_join(parts, " · ")
  end

  private

  # Times the log records for an event, in the words the page uses.
  TIMES = { "valid_until" => "window until", "locked_until" => "locked until", "accepted_at" => "code accepted" }.freeze

  def audit_change(key, value)
    label = key.to_s.humanize(capitalize: false)
    if value.is_a?(Array) && value.size == 2
      safe_join([ "#{label}: ", audit_value(value[0]), " → ", audit_value(value[1]) ])
    elsif TIMES.key?(key) && (time = audit_time(value))
      with_times("#{TIMES[key]} %s", local_time(time, :clock))
    else
      "#{label}: #{value.is_a?(String) ? value : value.to_json}"
    end
  end

  def audit_time(value)
    Time.iso8601(value.to_s)
  rescue ArgumentError
    nil
  end

  def audit_value(value)
    return "—" if value.nil?

    tag.span(value.is_a?(String) ? value : value.to_json, class: "font-mono text-xs")
  end
end

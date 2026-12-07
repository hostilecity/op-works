# Services (P4-INSTALL, ADR 0009): how a check reads, and an input's value as the page may show it.
module ServicesHelper
  def service_check_status(check)
    return tag.span("Not checked yet", class: "hint") unless check

    case check.state
    when "in_sync" then status(:ok, "In sync")
    when "drifted" then status(:warn, "Drifted: #{pluralize(check.changed_tasks, 'task')} would change")
    else status(:fail, "Check failed")
    end
  end

  # A secret input shows the name it is read from, never a value (AC-4.3).
  def service_input_value(value)
    case value
    when Hash then tag.span("secret #{value['secret']}", class: "font-mono text-xs")
    when Array then tag.span(value.join(", "), class: "font-mono text-xs")
    else tag.span(value.to_s, class: "font-mono text-xs")
    end
  end
end

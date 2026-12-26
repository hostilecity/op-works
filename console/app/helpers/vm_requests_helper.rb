# Request instance's steps (REQUEST-STEPS; mockups request-steps-*.html): the indicator's marks, and where each problem shows.
module VmRequestsHelper
  STEP_WORDS = { "instance" => "Instance", "volumes" => "Volumes", "services" => "Services", "review" => "Review" }.freeze

  # A step's mark in the indicator, and what it says to a screen reader: a tick, the current one's filled ring, an empty
  # ring, or ! for a problem.
  def request_step_mark(step)
    if @draft.tried?(step) && @request.problems_on(step).any? then [ "bad", "has a problem" ]
    elsif step == @step then [ "", nil ]
    elsif step == "review" then @draft.reached?(step) ? [ "open", "filled in" ] : [ "todo", "to do" ]
    elsif @draft.reached?(InstanceDraft::STEPS[InstanceDraft::STEPS.index(step) + 1]) then [ "done", "done" ]
    else [ "todo", "to do" ]
    end
  end

  # The errors of a field, or of a card or row: those whose options are exactly these.
  def request_problems(attribute, **where) = @request.errors.where(attribute).select { |error| error.options.slice(:row, :field, :service, :input) == where }

  # Errors as lines, each with what puts it right.
  def request_errors(errors, id: nil)
    return if errors.empty?

    tag.div(safe_join(errors.map { |error| tag.span(safe_join([ tag.svg(status_mark(:fail), width: 18, height: 18, viewBox: "0 0 24 24", "aria-hidden": "true"), tag.span(request_error_words(error)) ]), class: "rs-err") }), id:, class: "flex flex-col gap-1")
  end

  # What a problem's fix is called, where it is, and what else would do.
  def request_fix(fix)
    case fix
    when Instance then [ "Open it", instance_path(fix) ]
    when ChangeRequest then [ "Open it", change_request_path(fix) ]
    when :service_secrets then [ "Set it in Settings", service_secrets_path ]
    when :backup_bucket then [ "Set it up", edit_integration_path("backup_bucket"), "or choose None" ]
    when :fleet_cmdb then [ "Set it up", edit_integration_path("fleet_cmdb"), "or untick it" ]
    when :vm_access then [ "Open Instance access", edit_integration_path("vm_access") ]
    when :cloudflare then [ "Open Cloudflare", edit_integration_path("cloudflare") ]
    when :images then [ "Open Images", images_path ]
    when :sizes then [ "Set them in Settings", sizes_path ]
    end
  end

  # A link leaves the request open in its own tab.
  def request_error_words(error)
    # A name's problem may be a sentence of its own ("web-1 is already an instance"), or go on from the field's name ("must be").
    whole = %i[volumes services capacity accept_warning accept_volumes image access dns_zone base].include?(error.attribute) || (error.attribute == :name && !error.message.match?(/\A(?:must|is) /))
    message = whole ? error.message : error.full_message
    text, path, otherwise = request_fix(error.options[:fix])
    return message unless text

    safe_join([ "#{message.delete_suffix('.')}. ", link_to(text, path, target: "_blank", rel: "noopener", class: "underline"), (", #{otherwise}" if otherwise) ].compact)
  end

  # aria attributes of a field with problems, or its hint's id.
  def request_field(errors, id, hint: nil)
    bad = errors.any?
    { "aria-invalid": ("true" if bad), "aria-describedby": [ ("#{id}_error" if bad), hint ].compact.join(" ").presence, autofocus: (true if bad && focus_first_problem) }.compact
  end

  # True once: the first field with a problem on the page gets the focus.
  def focus_first_problem = !@problem_focused && (@problem_focused = true)
end

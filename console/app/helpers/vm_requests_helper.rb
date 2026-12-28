# Request instance's steps (REQUEST-STEPS; mockups request-steps-*.html): the indicator's marks, and where each problem shows.
module VmRequestsHelper
  STEP_WORDS = { "instance" => "Instance", "volumes" => "Volumes", "services" => "Services", "review" => "Review" }.freeze
  # What asks to go past 80% of the host: a question, on its step, not a problem.
  QUESTIONS = %i[accept_warning accept_volumes].freeze
  ASKED_NUMBERS = { vcpus: "Enter how many vCPUs", memory_gb: "Enter the memory in GB", disk_gb: "Enter the disk’s size in GB" }.freeze

  # A step's mark in the indicator, and what it says to a screen reader: a tick, the current one's filled ring, an empty
  # ring, or ! for a problem. A question still to answer (past 80% of the host) is no problem, but the step isn't done.
  def request_step_mark(step)
    problems = @draft.tried?(step) ? @request.problems_on(step) : []
    if problems.any? { QUESTIONS.exclude?(_1.attribute) } then [ "bad", "has a problem" ]
    elsif step == @step then [ "", nil ]
    elsif problems.any? then [ "open", "has a question" ]
    elsif step == "review" then @draft.reached?(step) ? [ "open", "filled in" ] : [ "todo", "to do" ]
    elsif @draft.reached?(InstanceDraft::STEPS[InstanceDraft::STEPS.index(step) + 1]) then [ "done", "done" ]
    else [ "todo", "to do" ]
    end
  end

  # Under an operating system's name on its card: its image and how old that is, or why it can't be chosen, and its support.
  def request_system_lines(family)
    warning = family.support_warning
    support = warning ? tag.span("Support #{warning}", class: ("ends" if family.supported?)) : tag.span("Supported until #{local_time_words(family.support_ends, :month)}")
    image = VmRequest.image(family.key)
    version = image && (image[:label].presence || File.basename(image[:ovf_path])).delete_prefix("#{family.key}-")
    safe_join([ tag.span(image ? [ version, image_age(image[:built_at]) ].compact.join(", ") : "No image yet"), support ])
  end

  # "3 days old", "2 weeks old", or nil when it isn't known.
  def image_age(built)
    return unless built

    days = ((Time.current - built) / 1.day).floor
    return "built today" if days.zero?

    "#{days < 7 ? pluralize(days, 'day') : pluralize(days / 7, 'week')} old"
  end

  # What the system chosen took away: "Plausible was removed: it isn’t available on Ubuntu 26.04 LTS yet."
  def request_dropped_words(entries)
    one = entries.one?
    "#{and_list(entries.map(&:title))} #{one ? 'was' : 'were'} removed: #{one ? 'it isn’t' : 'they aren’t'} available on #{ImageFamilies[@request.family].label} yet."
  end

  # The errors of a field, or of a card or row: those whose options are exactly these.
  def request_problems(attribute, **where) = @request.errors.where(attribute).select { |error| error.options.slice(:row, :field, :service, :input) == where }

  # Errors as lines, each with what puts it right. Past 80% of the host is a question, so it isn't red.
  def request_errors(errors, id:, of: id.delete_suffix("_error"))
    asks, wrong = errors.partition { QUESTIONS.include?(_1.attribute) }
    safe_join([ field_error(wrong.map { request_error_words(_1) }, id.delete_suffix("_error"), of:), field_error(asks.map { request_error_words(_1) }, "#{id.delete_suffix('_error')}_ask", of:, kind: :warn) ].compact)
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
    ask = request_ask(error) and return ask

    # A name's problem may be a sentence of its own ("web-1 is already an instance"), or go on from the field's name ("must be").
    whole = %i[volumes services capacity accept_warning accept_volumes image family access dns_zone base].include?(error.attribute) || (error.attribute == :name && !error.message.match?(/\A(?:must|is) /))
    message = whole ? error.message : error.full_message
    text, path, otherwise = request_fix(error.options[:fix])
    return message unless text

    safe_join([ "#{message.delete_suffix('.')}. ", link_to(text, path, target: "_blank", rel: "noopener", class: "underline"), (", #{otherwise}" if otherwise) ].compact)
  end

  def request_field(errors, id, hint: nil) = field_error_attributes(errors, id, hint:)

  # An empty field's words, or nil.
  def request_ask(error)
    row = @draft.rows.find { _1["id"] == error.options[:row] } if error.options[:field] == "name"
    return "Enter a name" if error.attribute == :name ? @request.name.blank? : row && row["name"].blank?

    ASKED_NUMBERS[error.attribute] if @draft.form[error.attribute.to_s].blank?
  end
end

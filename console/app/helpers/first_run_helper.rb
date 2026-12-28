# A new console's setup steps (FIRST-RUN, FR-1.4; mockup first-run.html), and what other pages say is missing meanwhile.
module FirstRunHelper
  def first_run = (@first_run ||= FirstRun.new)

  # Where a step is done, or nil for none: what it is at now, when something of it was started, else where it starts.
  def setup_step_path(step)
    return if step.nil?

    case record = first_run.now(step)&.record
    when Image then image_path(record)
    when Run then record.finished? ? images_path : run_path(record)
    when Tenant then tenant_page_path(record)
    when ChangeRequest then change_request_path(record)
    else setup_start_path(step)
    end
  end

  # In a button's place: what to do before it can be used.
  def setup_first(step, id: "setup_first") = link_to(step.first, setup_step_path(step), class: "act-why", id:)

  private

  def setup_start_path(step)
    case step.key
    when "authenticator" then setup_second_factor_path
    when "totals" then sizes_path
    when "image" then images_path
    when "tenant" then new_tenant_path
    when "instance" then new_vm_request_path
    else edit_integration_path(step.key)
    end
  end
end

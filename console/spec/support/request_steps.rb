# Request instance, step by step (REQUEST-STEPS): the posts a browser makes, each with the revision its page has.
module RequestSteps
  def page = Nokogiri::HTML(response.body)

  def request_id = (@request_id ||= SecureRandom.uuid)

  # A new request from here on.
  def another_request! = @request_id = SecureRandom.uuid

  def draft = InstanceDraft.find(request_id)

  def open_step(step, **query) = get(vm_request_step_path(request_id, step, **query))

  # A press on step's page: Continue, or the button given. revision: the page's, the draft's latest unless told.
  def press(step, form = {}, button: {}, revision: InstanceDraft.find_by(id: request_id)&.revision.to_i)
    post vm_request_step_path(request_id, step), params: { vm_request: form, revision:, **button }
  end

  def follow = (follow_redirect! while response.redirect? && response.location.include?("/instances/request/"))

  # The services the page sends: those ticked, their inputs, disks and backups.
  def cards(*selected, inputs: {}, disks: {}, backups: {}) = { shown: "1", selected: selected.index_with { "1" }, inputs:, disks:, backups: }

  # New volumes as their rows are posted, by ids nobody has yet: the draft gives each its own.
  def volume_rows(*rows) = { rows: rows.each_with_index.to_h { |row, i| [ (900 + i).to_s, row ] } }

  # Through the steps as far as they let it, then sent, unless review: true stops there. Ends on the page that stopped it. deploy_key: what
  # Review was told of it, nil for nothing yet; most specs aren't about it.
  def ask(volumes: nil, services: nil, review: false, deploy_key: "none", **instance)
    press("instance", { **defaults, **instance })
    return follow unless response.location.end_with?("/volumes")

    press("volumes", volumes || {})
    return follow unless response.location.end_with?("/services")

    press("services", services || cards)
    draft.update_columns(form: draft.form.merge("deploy_key" => deploy_key)) if deploy_key
    follow
    send_request if response.request.path.end_with?("/review") && !review
  end

  # Request instance, from the Review just shown.
  def send_request(seen: page.at_css("input[name=seen]")["value"])
    press("review", button: { seen: })
    follow
  end
end

RSpec.configure { |config| config.include RequestSteps, :request_steps }

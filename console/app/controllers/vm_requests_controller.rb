# Request a VM (P2-REQUEST, FR-2.2; mockup request.html). Check shows the capacity check and any problem without
# requesting anything; Open pull request creates the change and its first run (VmRequest#submit!): with the fleet agent,
# the worker pre-registers the host in fleet-cmdb first (ADR 0015).
class VmRequestsController < ApplicationController
  before_action -> { response.headers["Cache-Control"] = "no-store" }

  # The project comes from the link that opened the form (a project's page, or a list filtered to one project), and is
  # then fixed; else the form's own Project select, which lists every project and names why each that can't take a VM
  # can't (PROJECT-PAGES). A project that can't take a VM is never chosen for the operator: one the link names says why
  # before the form is filled, and nothing else yet.
  def new
    choices = VmRequest.project_choices
    asked = params[:project].presence_in(choices.map(&:first))
    open = choices.filter_map { |project, reason| project unless reason }
    @request = VmRequest.new(project: asked || open.first)
    @fixed = open.include?(asked)
    @refused = asked unless @fixed || asked.nil?
    @request.errors.add(:project, "#{asked} #{VmRequest.refusal(asked)}") if @refused
  end

  def create
    @request = VmRequest.new(request_params)
    # Fixed stays fixed while the project can still take a VM; once it can't, the select comes back with the reason.
    @fixed = params[:fixed].present? && VmRequest.project_choices.include?([ @request.project, nil ])
    if params[:check].present?
      @request.validate
      return render(:new, status: (@request.errors.any? ? :unprocessable_content : :ok))
    end

    change = @request.submit!(actor: Current.operator)
    return render(:new, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Requested #{@request.name}. The worker is #{'pre-registering it in fleet-cmdb, then ' if @request.fleet_agent}opening the pull request and planning it."
  end

  private

  def request_params
    form = params[:vm_request].is_a?(ActionController::Parameters) ? params[:vm_request] : ActionController::Parameters.new
    form.permit(:project, :name, :dns_zone, :size, :vcpus, :memory_gb, :disk_gb, :fleet_agent, :accept_warning)
  end
end

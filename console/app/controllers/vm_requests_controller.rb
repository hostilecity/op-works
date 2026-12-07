# Request a VM (P2-REQUEST, FR-2.2; mockup request.html). Check shows the capacity check and any problem without
# requesting anything; Open pull request creates the change and its first run (VmRequest#submit!): with the fleet agent,
# the worker pre-registers the host in fleet-cmdb first (ADR 0015).
class VmRequestsController < ApplicationController
  before_action -> { response.headers["Cache-Control"] = "no-store" }

  def new
    @request = VmRequest.new(project: helpers.current_project || helpers.projects.first)
  end

  def create
    @request = VmRequest.new(request_params)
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
    form.permit(:project, :name, :network, :size, :vcpus, :memory_gb, :disk_gb, :fleet_agent, :accept_warning)
  end
end

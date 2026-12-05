# Request a VM (P2-REQUEST, FR-2.2; mockup request.html). Check shows the capacity check and any problem without
# requesting anything; Open pull request creates the change and its propose run (VmRequest#submit!). The token field is
# write-only: it is never sent back, even when the form is shown again with errors.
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

    redirect_to change_request_path(change), notice: "Requested #{@request.name}. The worker is opening the pull request and planning it."
  end

  private

  def request_params
    form = params[:vm_request].is_a?(ActionController::Parameters) ? params[:vm_request] : ActionController::Parameters.new
    form.permit(:project, :name, :size, :vcpus, :memory_gb, :disk_gb, :fleet_agent, :fleet_token, :accept_warning)
  end
end

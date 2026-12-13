# A project's tenant (ACCESS-SEGMENTS, ADR 0021). Create tenant (mockup tenant-new.html; started from Projects or a legacy
# project's page, PROJECT-PAGES): a project in config/console.yml without one gets a posture, and change 1 opens
# (TenantRequest). Its deletion (part 5), on the project's page: Delete for a ready tenant, Cancel for one stuck in the
# fallback, Clear for a row left creating, each once the project's name is typed (ConfirmsName).
class TenantsController < ApplicationController
  include ConfirmsName
  include ShowsProjectPage

  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :load_tenant, only: %i[destroy unassigned]

  # The project comes from the link (a legacy project's page, or its row on Projects), else the first without a tenant.
  def new
    @request = TenantRequest.new(project: params[:project].presence_in(TenantRequest.projects) || TenantRequest.projects.first, posture: "protected")
  end

  def create
    form = params[:tenant_request].is_a?(ActionController::Parameters) ? params[:tenant_request] : ActionController::Parameters.new
    @request = TenantRequest.new(**form.permit(:project, :posture).to_h.symbolize_keys)
    change = @request.submit!(actor: Current.operator)
    return render(:new, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Creating tenant #{@request.project}. The worker is opening the pull request and planning both roots."
  end

  def destroy
    return refuse_unconfirmed_name(@tenant.project, template: "projects/show") unless name_confirmed?(@tenant.project)

    result = @deletion.submit!(actor: Current.operator)
    return render("projects/show", status: :unprocessable_content) unless result

    case result
    when :cleared then redirect_to project_path(@project), notice: "Tenant #{@project} is cleared: nothing of it was on main. Its VLAN ID and /28 are free again."
    when ChangeRequest then redirect_to change_request_path(result), notice: "Deleting tenant #{@project}. The worker is opening the pull request and planning it."
    else redirect_to run_path(result), notice: "Deleting tenant #{@project}: the worker is unassigning its interface in OPNsense."
    end
  end

  # The owner unassigned the interface by hand, after OPNsense refused the worker: a run checks it, then the deletion
  # goes on. If the key couldn't read enough to check it, a second confirmation (unchecked) goes on without the check.
  def unassigned
    unless helpers.unassign_by_hand?(@tenant)
      return redirect_to(project_path(@project, anchor: "delete"), alert: "Tenant #{@project} isn't waiting for its interface to be unassigned.")
    end

    step = helpers.unchecked_hand_step?(@tenant) ? "confirm" : "verify"
    run = Runs.start!(job_type: "tenant_unassign", parameters: { project: @project, step: }, actor: Current.operator)
    redirect_to run_path(run), notice: step == "confirm" ? "Going on with #{@tenant.interface_name} unassigned, as you confirmed." : "Checking that #{@tenant.interface_name} is unassigned."
  end

  private

  # The project's page, which a refused deletion renders again, its delete card in place.
  def load_tenant
    @project = params[:project].to_s.first(64)
    tenant = Tenant.find_by(project: @project) if Projects.vm.include?(@project)
    return redirect_to(projects_path, alert: "#{Projects.vm.include?(@project) ? @project : 'That project'} has no tenant.") unless tenant

    load_project_page(@project)
  end
end

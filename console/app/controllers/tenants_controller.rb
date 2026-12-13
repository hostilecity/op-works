# A project's tenant (ACCESS-SEGMENTS, ADR 0021): its VLAN, /28 and state, and its deletion (part 5): Delete for a ready
# tenant, Cancel for one stuck in the fallback, Clear for a row left creating, each once the project's name is typed
# (ConfirmsName). The project's page (PROJECT-PAGES, #228) takes this card when it's built.
class TenantsController < ApplicationController
  include ConfirmsName

  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :load_tenant

  def show; end

  def destroy
    return refuse_unconfirmed_name(@tenant.project, action: :show) unless name_confirmed?(@tenant.project)

    result = @deletion.submit!(actor: Current.operator)
    return render(:show, status: :unprocessable_content) unless result

    case result
    when :cleared then redirect_to project_tenant_path(@project), notice: "Tenant #{@project} is cleared: nothing of it was on main. Its VLAN ID and /28 are free again."
    when ChangeRequest then redirect_to change_request_path(result), notice: "Deleting tenant #{@project}. The worker is opening the pull request and planning it."
    else redirect_to run_path(result), notice: "Deleting tenant #{@project}: the worker is unassigning its interface in OPNsense."
    end
  end

  # The owner unassigned the interface by hand, after OPNsense refused the worker: a run checks it, then the deletion
  # goes on. If the key couldn't read enough to check it, a second confirmation (unchecked) goes on without the check.
  def unassigned
    return redirect_to(project_tenant_path(@project), alert: "Tenant #{@project} isn't waiting for its interface to be unassigned.") unless unassign_by_hand?

    step = unchecked_hand_step? ? "confirm" : "verify"
    run = Runs.start!(job_type: "tenant_unassign", parameters: { project: @project, step: }, actor: Current.operator)
    redirect_to run_path(run), notice: step == "confirm" ? "Going on with #{@tenant.interface_name} unassigned, as you confirmed." : "Checking that #{@tenant.interface_name} is unassigned."
  end

  private

  def load_tenant
    @project = params[:project].to_s.first(64)
    @tenant = Tenant.find_by(project: @project) if Projects.vm.include?(@project)
    return redirect_to(root_path, alert: "#{Projects.vm.include?(@project) ? @project : 'That project'} has no tenant.") unless @tenant

    @deletion = TenantDeletion.new(tenant: @tenant)
  end

  def unassign_by_hand? = @tenant.state == "deleting" && @tenant.deletion_step == :unassign && @tenant.note.present? && !@tenant.unassigning?
  helper_method :unassign_by_hand?

  def unchecked_hand_step? = @tenant.note.to_s.start_with?(Runs::TenantUnassignJob::UNCHECKED)
  helper_method :unchecked_hand_step?
end

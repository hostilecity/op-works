# A project's tenant (ACCESS-SEGMENTS, ADR 0021). Create tenant (mockup tenant-new.html; started from Projects or a legacy
# project's page, PROJECT-PAGES): a project in config/console.yml without one gets a posture, and change 1 opens
# (TenantRequest). Its deletion (part 5), on the project's page: Delete for a ready tenant, Cancel for one stuck in the
# fallback, Clear for a row left creating, each once the project's name is typed (ConfirmsName). Its assignment's hand
# step (ADR 0021 section 5's fallback), on the project's page too: the identifier OPNsense gave it, checked, or Try again.
class TenantsController < ApplicationController
  include ConfirmsName
  include ShowsProjectPage

  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :load_tenant, only: %i[destroy unassigned assign]

  # The temporary page ACCESS-SEGMENTS part 5 had, before the project's page: its card is there now.
  def show
    project = params[:project].to_s
    raise ActionController::RoutingError, "no project #{project.first(64)}" unless Projects.vm.include?(project)

    redirect_to project_path(project, anchor: "delete"), status: :moved_permanently
  end

  # The project comes from the link (a legacy project's page, or its row on Projects), else the first without a tenant.
  # The posture starts at protected, or the first with room when protected has none.
  def new
    posture = [ "protected", *Tenants::POSTURES ].find { Tenant.next_free(_1) } || "protected"
    @request = TenantRequest.new(project: params[:project].presence_in(TenantRequest.projects) || TenantRequest.projects.first, posture:)
  end

  def create
    form = params[:tenant_request].is_a?(ActionController::Parameters) ? params[:tenant_request] : ActionController::Parameters.new
    @request = TenantRequest.new(**form.permit(:project, :posture).to_h.symbolize_keys)
    change = @request.submit!(actor: Current.operator)
    return render(:new, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Creating tenant #{@request.project}. The worker is opening the pull request and planning both roots."
  end

  def destroy
    deletion = TenantDeletion.new(tenant: @tenant)
    unless name_confirmed?(@tenant.project)
      show_refused(deletion:, why: "it wasn't confirmed")
      return refuse_unconfirmed_name(@tenant.project, template: "projects/show")
    end

    result = deletion.submit!(actor: Current.operator)
    return render_refused(deletion:, why: "it was refused") unless result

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

  # The hand step's two buttons: I've assigned it (verify, with the identifier OPNsense gave it), and Try again (assign).
  def assign
    step = params[:step].presence_in(Tenant::ASSIGN_STEPS)
    run = step && @tenant.start_assignment!(actor: Current.operator, step:, interface: params[:interface].to_s.strip.first(16))
    return redirect_to(run_path(run), notice: step == "verify" ? "Checking #{@tenant.interface_name} in OPNsense." : "Assigning #{@tenant.interface_name} in OPNsense again.") if run

    redirect_to project_path(@project, anchor: "assign"), alert: "Tenant #{@project} can't take that step now: its first change isn't applied, it isn't waiting for it, or a run is already assigning it."
  rescue Runs::Refused => e
    load_project_page(@project)
    @assign_error = e.errors.values.to_sentence.upcase_first
    flash.now[:alert] = helpers.safe_join([ "Nothing was started: ", helpers.link_to("see the assignment", "#assign", class: "underline"), "." ])
    render "projects/show", status: :unprocessable_content
  end

  private

  def load_tenant
    @project = params[:project].to_s.first(64)
    @tenant = Tenant.find_by(project: @project) if Projects.vm.include?(@project)
    redirect_to(projects_path, alert: "#{Projects.vm.include?(@project) ? @project : 'That project'} has no tenant.") unless @tenant
  end

  # A refused or unconfirmed deletion: the project's page again, its delete card with the reason, and a note at the top
  # that says nothing was done and links to it, since the card is at the foot of the page.
  def show_refused(deletion:, why:)
    load_project_page(@project, deletion:)
    flash.now[:alert] = helpers.safe_join([ "Nothing was done, as #{why}: ", helpers.link_to("see the tenant's card", "#delete", class: "underline"), "." ])
  end

  def render_refused(deletion:, why:)
    show_refused(deletion:, why:)
    render "projects/show", status: :unprocessable_content
  end
end

# Request a VM (P2-REQUEST, FR-2.2; mockup request.html). Check shows the capacity check and any problem without
# requesting anything; Open pull request creates the change and its first run (VmRequest#submit!): with the fleet agent,
# the worker pre-registers the host in fleet-cmdb first (ADR 0015).
class VmRequestsController < ApplicationController
  before_action -> { response.headers["Cache-Control"] = "no-store" }

  # The tenant comes from the link that opened the form (a tenant's page, or a list filtered to one tenant), and is then
  # fixed; else the form's own Tenant select, which lists every new tenant and names why each that can't take a VM can't
  # (PROJECT-PAGES, TENANT-RENAME). A tenant that can't take a VM is never chosen for the operator: one the link names
  # (a legacy tenant too) says why before the form is filled, and nothing else yet.
  def new
    choices = VmRequest.tenant_choices
    asked = params[:tenant].presence_in(Tenants::Roots.tenants)
    open = choices.filter_map { |key, reason| key unless reason }
    @request = VmRequest.new(tenant: asked || open.first)
    @fixed = open.include?(asked)
    @refused = asked unless @fixed || asked.nil?
    @request.errors.add(:tenant, "#{Tenants::Roots.label(asked)} #{VmRequest.refusal(Tenant.by_key(asked))}") if @refused
  end

  def create
    @request = VmRequest.new(request_params)
    # Fixed stays fixed while the tenant can still take a VM; once it can't, the select comes back with the reason.
    @fixed = params[:fixed].present? && VmRequest.tenant_choices.include?([ @request.tenant, nil ])
    if params[:check].present?
      @request.validate
      return render(:new, status: (@request.errors.any? ? :unprocessable_content : :ok))
    end

    change = @request.submit!(actor: Current.operator)
    return render(:new, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Requested #{@request.name}. The worker is #{'pre-registering it in fleet-cmdb, then ' if @request.fleet_agent}opening the pull request and planning it.#{' Its services are installed once it is created.' if @request.services.any?}"
  end

  private

  def request_params
    form = params[:vm_request].is_a?(ActionController::Parameters) ? params[:vm_request] : ActionController::Parameters.new
    values = form.permit(:tenant, :name, :dns_zone, :size, :vcpus, :memory_gb, :disk_gb, :fleet_agent, :accept_warning)
    # The Services step (SERVICES-MARKETPLACE): which services, and their inputs, keyed by the catalog's roles.
    services = form[:services].is_a?(ActionController::Parameters) ? form[:services] : nil
    return values unless services

    values.to_h.merge("services" => { "selected" => hash_param(services[:selected]), "inputs" => hash_param(services[:inputs]),
                                      "backups" => services[:backups].is_a?(ActionController::Parameters) ? services[:backups].permit(:choice, :method, :interval, :at).to_h : {} })
  end

  def hash_param(value) = value.is_a?(ActionController::Parameters) ? value.permit!.to_h : {}
end

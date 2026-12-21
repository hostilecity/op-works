# Request a VM (P2-REQUEST, FR-2.2; mockup request.html). Check shows the capacity check and any problem without
# requesting anything; Open pull request creates the change and its first run (VmRequest#submit!). The fleet agent is a
# service like the others, installed after the VM is created (FLEET-AGENT-SERVICE).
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
    # The Volumes step's buttons (VOLUME-DISKS part 4) change the form, and nothing is checked or requested yet.
    return render(:new) if volume_step

    if params[:check].present?
      @request.validate
      return render(:new, status: (@request.errors.any? ? :unprocessable_content : :ok))
    end

    change = @request.submit!(actor: Current.operator)
    return render(:new, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Requested #{@request.name}. The worker is opening the pull request and planning it.#{' Its services are installed once it is created.' if @request.services.any?}"
  end

  private

  # Add volume (an empty row), Remove (a row, by its place), Attach (the unattached volume picked) or Detach (an attached
  # one, by id). True when the form asked one of them.
  def volume_step
    rows = @request.volume_rows
    ids = Array(@request.attach_ids).map(&:to_s)
    if params[:add_volume].present? then rows << { "name" => "", "size_gb" => "" } if rows.size < VmRequest::MAX_VOLUMES
    elsif params[:remove_volume].present? then rows.delete_at(params[:remove_volume].to_i) if params[:remove_volume].to_s.match?(/\A\d+\z/) && params[:remove_volume].to_i < rows.size
    elsif params[:attach_volume].present? then ids |= [ params[:attach_pick].to_s ].compact_blank
    elsif params[:detach_volume].present? then ids -= [ params[:detach_volume].to_s ]
    else return false
    end
    @request = VmRequest.new(request_params.to_h.merge("volumes" => rows, "attach_ids" => ids))
    true
  end

  def request_params
    form = params[:vm_request].is_a?(ActionController::Parameters) ? params[:vm_request] : ActionController::Parameters.new
    values = form.permit(:tenant, :name, :dns_zone, :size, :vcpus, :memory_gb, :disk_gb, :accept_warning, attach_ids: [])
    # The Volumes step (VOLUME-DISKS part 4): its rows, by their place, and the unattached volumes it attaches.
    rows = form[:volumes].is_a?(ActionController::Parameters) ? form[:volumes].permit!.to_h.sort_by { _1.first.to_i }.first(VmRequest::MAX_VOLUMES).map { |_, row| row.is_a?(Hash) ? row.slice("name", "size_gb") : {} } : []
    values = values.merge(volumes: rows)
    # The Services step (SERVICES-MARKETPLACE): which services, and their inputs, keyed by the catalog's roles.
    services = form[:services].is_a?(ActionController::Parameters) ? form[:services] : nil
    return values unless services

    values.to_h.merge("services" => { "selected" => hash_param(services[:selected]), "inputs" => hash_param(services[:inputs]),
                                      "backups" => services[:backups].is_a?(ActionController::Parameters) ? services[:backups].permit(:choice, :method, :interval, :at).to_h : {} })
  end

  def hash_param(value) = value.is_a?(ActionController::Parameters) ? value.permit!.to_h : {}
end

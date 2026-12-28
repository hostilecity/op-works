# A new tenant's network (ACCESS-SEGMENTS, ADR 0021, ADR 0023 point 3). Create tenant (mockup tenant-new.html; started
# from Tenants): a name and a posture, and change 1 opens (TenantRequest). Its deletion (part 5), on its page: Delete
# for a ready tenant, Cancel for one stuck in the fallback, Clear for a row left creating, each once the tenant's name is
# typed (ConfirmsName). Its assignment's hand step (ADR 0021 section 5's fallback), on its page too: the identifier
# OPNsense gave it, checked, or Try again. Write its root (TENANT-CREATE), on the page of a ready tenant made before
# TENANT-CREATE: one change with its root's four generated files (TenantRootRequest). A legacy tenant has no network,
# so none of these is its.
class TenantNetworksController < ApplicationController
  include ConfirmsName
  include ShowsTenantPage

  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :load_tenant, only: %i[destroy unassigned assign root add_rail drop_rail rail_unassigned]

  # Protected is chosen at first, or the first with room when protected has none; name and postures as a change that
  # failed had them (MakeAgainHelper).
  def new
    postures = Tenants::POSTURES & Array(params[:postures]).map(&:to_s)
    postures = [ [ "protected", *Tenants::POSTURES ].find { Tenant.next_free(_1) } || "protected" ] if postures.empty?
    @request = TenantRequest.new(name: params[:name].to_s.first(24), postures:)
  end

  def create
    form = params[:tenant_request].is_a?(ActionController::Parameters) ? params[:tenant_request] : ActionController::Parameters.new
    @request = TenantRequest.new(**form.permit(:name, postures: []).to_h.symbolize_keys)
    change = @request.submit!(actor: Current.operator)
    return render(:new, status: :unprocessable_content) unless change

    redirect_to change_request_path(change), notice: "Creating tenant #{@request.name}. It needs your approval once it is ready."
  end

  # Write its root: the change, or the page again with why it can't open now.
  def root
    request = TenantRootRequest.new(tenant: @tenant)
    change = request.submit!(actor: Current.operator)
    return redirect_to(change_request_path(change), notice: "Preparing #{@tenant.name} for instances. It needs your approval once it is ready.") if change

    redirect_to tenant_path(@tenant.name, anchor: "root_heading"), alert: "Nothing was opened: #{request.errors.full_messages.to_sentence.downcase_first}"
  end

  def destroy
    deletion = TenantDeletion.new(tenant: @tenant)
    unless name_confirmed?(@tenant.name)
      show_refused(deletion:, why: "it wasn't confirmed")
      return refuse_unconfirmed_name(@tenant.name, template: "tenants/show")
    end

    result = deletion.submit!(actor: Current.operator)
    return render_refused(deletion:, why: "it was refused") unless result

    case result
    when :cleared then redirect_to tenant_path(@tenant.name), notice: "Tenant #{@tenant.name} is cleared: nothing of it was on main. Its VLAN ID and /28 are free again."
    when ChangeRequest then redirect_to change_request_path(result), notice: "Deleting tenant #{@tenant.name}. It needs your approval once it is ready."
    else redirect_to run_path(result), notice: "Deleting tenant #{@tenant.name}: the worker is unassigning its interface in OPNsense."
    end
  end

  # The owner unassigned the interface by hand, after OPNsense refused the worker: a run checks it, then the deletion
  # goes on. If the key couldn't read enough to check it, a second confirmation (unchecked) goes on without the check.
  def unassigned
    unless @tenant.unassign_by_hand?
      return redirect_to(tenant_path(@tenant.name, tab: "settings", anchor: "delete"), alert: "Tenant #{@tenant.name} isn't waiting for its interface to be unassigned.")
    end

    step = helpers.unchecked_hand_step?(@tenant) ? "confirm" : "verify"
    run = Runs.start!(job_type: "tenant_unassign", parameters: { tenant: @tenant.key, step: }, actor: Current.operator)
    redirect_to run_path(run), notice: step == "confirm" ? "Going on with #{@tenant.rail_to_unassign.interface_name} unassigned, as you confirmed." : "Checking that #{@tenant.rail_to_unassign.interface_name} is unassigned."
  end

  def add_rail
    addition = RailAddition.new(tenant: @tenant, posture: params[:posture])
    change = addition.submit!(actor: Current.operator)
    return redirect_to(change_request_path(change), notice: "Adding a #{addition.posture} rail to #{@tenant.name}. It needs your approval once it is ready.") if change

    @rail_addition = addition
    show_settings
  end

  # Drop, or go on with one that stopped.
  def drop_rail
    drop = rail_drop or return
    result = drop.submit!(actor: Current.operator)
    unless result
      @rail_drop = drop
      return show_settings
    end

    case result
    when ChangeRequest then redirect_to change_request_path(result), notice: "Dropping #{@tenant.name}'s #{drop.rail.posture} rail. It needs your approval once it is ready."
    when Run then redirect_to run_path(result), notice: "Dropping #{@tenant.name}'s #{drop.rail.posture} rail: the worker is unassigning its interface in OPNsense."
    else redirect_to tenant_path(@tenant.name, tab: "settings"), notice: "#{@tenant.name}'s #{drop.rail.posture} rail is dropped."
    end
  end

  # As unassigned, for one rail.
  def rail_unassigned
    drop = rail_drop or return
    return redirect_to(tenant_path(@tenant.name, tab: "settings"), alert: "#{@tenant.name}'s #{drop.rail.posture} rail isn't waiting for its interface to be unassigned.") unless drop.by_hand?

    redirect_to run_path(Runs.start!(job_type: "tenant_unassign", parameters: { tenant: @tenant.key, step: drop.unchecked? ? "confirm" : "verify", rail: drop.rail.posture }, actor: Current.operator)),
                notice: "Checking that #{drop.rail.interface_name} is unassigned."
  end

  # The hand step's two buttons: I've assigned it (verify, with the identifier OPNsense gave it), and Try again (assign).
  def assign
    step = params[:step].presence_in(Tenant::ASSIGN_STEPS)
    rail = (@tenant.rail_for(params[:rail]) if params[:rail].present? || !@tenant.several_rails?) # none asked for, of several: each that waits
    names = (rail ? [ rail ] : @tenant.waiting_rails).map(&:interface_name).to_sentence
    run = step && @tenant.start_assignment!(actor: Current.operator, step:, interface: params[:interface].to_s.strip.first(16), rail: (rail if @tenant.railed?))
    return redirect_to(run_path(run), notice: step == "verify" ? "Checking #{names} in OPNsense." : "Assigning #{names} in OPNsense again.") if run

    redirect_to tenant_path(@tenant.name, anchor: "assign"), alert: "Tenant #{@tenant.name} can't take that step now: its first change isn't applied, it isn't waiting for it, or a run is already assigning it."
  rescue Runs::Refused => e
    load_tenant_page(@tenant)
    @assign_error = e.errors.values.to_sentence.upcase_first
    flash.now[:alert] = helpers.safe_join([ "Nothing was started: ", helpers.link_to("see the assignment", "#assign", class: "underline"), "." ])
    render "tenants/show", status: :unprocessable_content
  end

  private

  # The new tenant the path names (the route checks the name's shape); a legacy tenant or an unknown name has none.
  def load_tenant
    name = params[:name].to_s
    @tenant = Tenant.current.networked.find_by(key: name)
    redirect_to(tenants_path, alert: "There is no new tenant #{name}: only a new tenant has a network to assign or delete.") unless @tenant
  end

  def rail_drop
    rail = (@tenant.rail_for(params[:rail]) if @tenant.several_rails?)
    return RailDrop.new(tenant: @tenant, rail:) if rail

    redirect_to(tenant_path(@tenant.name, tab: "settings"), alert: "#{@tenant.name} has no #{params[:rail]} rail to drop.")
    nil
  end

  # Its Settings again, with why nothing was done.
  def show_settings
    params[:tab] = "settings"
    load_tenant_page(@tenant.reload)
    render "tenants/show", status: :unprocessable_content
  end

  # A refused or unconfirmed deletion: the tenant's page again, its delete card with the reason, and a note at the top
  # that says nothing was done and links to it, since the card is at the foot of its Settings tab.
  def show_refused(deletion:, why:)
    load_tenant_page(@tenant, deletion:)
    flash.now[:alert] = helpers.safe_join([ "Nothing was done, as #{why}: ", helpers.link_to("see the tenant's card", "#delete", class: "underline"), "." ])
  end

  def render_refused(deletion:, why:)
    show_refused(deletion:, why:)
    render "tenants/show", status: :unprocessable_content
  end
end

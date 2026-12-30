# A tenant's rules (ACCESS-PORTS, FR-6.3, FR-6.5; mockups access-v4-tenant*.html, access-v4-add-inbound.html,
# access-v4-edit-rule.html): one TenantAccessRequest operation on its access file, as a change of the network project or
# added to the one waiting for approval; and the one change that moves its VMs' own access files into it
# (AccessMigration). A refused form is shown again on the Network tab it came from (origin: a tenant's key), drawer open.
#
# The drawers send a source as "tenant:fleet", targets as "<vm>/<port>" with each WAN port by target, and an outbound rule's
# aliases by name (this tenant's egress, a rule each) or its destination as "port:<tenant>:<vm>/<port>" (a rule from this
# tenant in that tenant's file).
class TenantAccessController < ApplicationController
  include ShowsTenantPage

  before_action :load_tenant

  def change
    form = params[:tenant_access_request].is_a?(ActionController::Parameters) ? params[:tenant_access_request] : ActionController::Parameters.new
    values = form.permit(:operation, :source, :id, :reason, :alias, :ports, :protocol, :destination, :source_tenant, :target, :rail, targets: [], aliases: [], wan_ports: {}).to_h
    tenant, operation = @tenant, values.delete("operation")
    tenant, operation, values = outbound(values) if operation == "outbound"
    @access_attempt = TenantAccessRequest.new(tenant:, operation:, params: values)
    change = @access_attempt.submit!(actor: Current.operator)
    return refused unless change

    redirect_to change_request_path(change), notice: "Changing #{tenant.name}'s rules. It needs your approval once it is ready."
  end

  def migrate
    @access_attempt = AccessMigration.new(tenant: @tenant)
    change = @access_attempt.submit!(actor: Current.operator)
    return refused unless change

    redirect_to change_request_path(change), notice: "Moving #{@tenant.name}'s rules together. It needs your approval once it is ready."
  end

  private

  def load_tenant
    @tenant = Tenant.current.networked.find_by(key: params[:name].to_s) or raise ActionController::RoutingError, "no tenant #{params[:name].to_s.first(64)}"
  end

  # Outbound rules: to aliases, this tenant's egress; to another tenant's VM port, a rule from this tenant there. The
  # destination type picked says which, whatever is left selected under the other one.
  def outbound(values)
    kind, rest = values.delete("destination").to_s.split(":", 2)
    return [ @tenant, "egress", values.slice("aliases", "ports", "protocol", "rail") ] unless (params[:destination_type].presence || kind) == "port"

    key, target = rest.to_s.split(":", 2)
    other = Tenant.current.networked.find_by(key: key.to_s) || @tenant
    [ other, "allow_from", values.slice("reason").merge("source_tenant" => ((@tenant.rail_for(values["rail"]) if values["rail"].present?) || @tenant).key, "target" => target.to_s) ]
  end

  # The page it came from, with the drawer that sent it open and the reasons at its top.
  def refused
    page = Tenant.current.find_by(key: params[:origin].to_s) || @tenant
    load_tenant_page(page)
    params[:tab] = "access"
    render("tenants/show", status: :unprocessable_content)
  end
end

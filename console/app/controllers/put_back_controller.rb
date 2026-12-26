# Put it back (APPLY-MAIN; mockup put-back.html): the button on an instance or a tenant that differs from what main says. It
# opens a change, which asks for the approval and the code; refused, it says why on the page it came from.
class PutBackController < ApplicationController
  def instance
    instance = Instance.current.find(params[:id])
    submit(PutBackRequest.new(tenant: Tenant.current.find_by!(key: instance.tenant), instance:), instance.name, back: instance_path(instance, anchor: "drift_heading"))
  end

  # The path says which tenant of the name it is, never the query string (TenantsController#show).
  def tenant
    tenant = Tenant.current.find_by!(key: Tenants::Roots.key_for(params[:name].to_s, legacy: request.path_parameters[:legacy] == "1"))
    submit(PutBackRequest.new(tenant:), tenant.name, back: helpers.tenant_page_path(tenant, anchor: "drift_heading"))
  end

  private

  def submit(form, name, back:)
    change = form.submit!(actor: Current.operator)
    return redirect_to(change_request_path(change), notice: "Putting #{name} back. It needs your approval once it is ready.") if change

    redirect_to back, alert: "Nothing was done. #{form.errors.map(&:message).join(' ')}"
  end
end

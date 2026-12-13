# Tenants (PROJECT-PAGES, TENANT-RENAME, FR-6.7, FR-S.7, FR-1.2; mockups tenants.html, tenant.html, tenant-legacy.html
# and tenant-*.html). The list: every tenant, new ones first, then the legacy tenants tagged Legacy, the VMs still to move
# off the legacy /24s, and the room left in each posture. A tenant's page: its header, a rail and tabs (VMs, Access,
# Activity, Backups); a new tenant's is where a VM request starts, a legacy one's offers only Move VMs out. Read-only:
# every change starts from a page of its own.
class TenantsController < ApplicationController
  include ShowsTenantPage

  def index
    @pages = Tenant.current.ordered.map { TenantPage.new(_1) }
  end

  # /tenants/<name> is the new tenant of that name, /tenants/legacy/<name> the legacy one: any other is a 404, and nothing
  # else is ever read as one. Which one is the route's to say, never the query string's (?legacy=1).
  def show
    key = Tenants::Roots.key_for(params[:name].to_s, legacy: request.path_parameters[:legacy] == "1")
    tenant = Tenant.current.by_key(key) or raise ActionController::RoutingError, "no tenant #{key.first(64)}"

    load_tenant_page(tenant)
  end
end

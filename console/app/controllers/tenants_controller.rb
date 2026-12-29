# Tenants (TENANTS-LIST-V2, PROJECT-PAGES, TENANT-RENAME, FR-6.7, FR-S.7, FR-1.2; mockups tenants-v2.html, tenant.html,
# tenant-legacy.html and tenant-*.html). The list (TenantsList): every tenant, new ones first, then the legacy tenants
# tagged Legacy, narrowed by a search, a posture and Needs attention. A tenant's page: its header, a rail and tabs (VMs, Access,
# Activity); a new tenant's is where a VM request starts, a legacy one's offers only Move VMs out. Read-only:
# every change starts from a page of its own.
class TenantsController < ApplicationController
  include ShowsTenantPage

  # The filters are query parameters, as on Instances, so a filtered list can be linked and works without script.
  # Deleted legacy tenants (LEGACY-TENANT-DELETE) are hidden; ?deleted=1, the list's Show deleted, lists them below.
  def index
    tenants = Tenant.current.ordered.to_a
    instances = Instance.current.where(tenant: tenants.map(&:key)).to_a
    sources = helpers.instance_signal_sources(instances)
    @list = TenantsList.new(tenants:, instance_rows: helpers.instance_rows(instances, sources:), services: sources.services.values)
    @filters = { q: params[:q].to_s.strip.first(100).presence, posture: params[:posture].presence_in(Tenants::POSTURES), show: ("attention" if params[:show] == "attention") }
    found = @filters[:q] ? @list.rows.select { _1.matches?(@filters[:q]) } : @list.rows
    @counts = { nil => found.size, **Tenants::POSTURES.index_with { |posture| found.count { _1.postures.include?(posture) } } }
    found = found.select { _1.postures.include?(@filters[:posture]) } if @filters[:posture]
    @needing_attention = found.count { _1.status.needs_you? }
    @rows = @filters[:show] ? found.select { _1.status.needs_you? } : found
    @deleted_count = Tenant.deleted.count
    @deleted = Tenant.deleted.includes(:delete_change_request).order(:name).to_a if params[:deleted] == "1"
  end

  # /tenants/<name> is the new tenant of that name, /tenants/legacy/<name> the legacy one: any other is a 404, and nothing
  # else is ever read as one. Which one is the route's to say, never the query string's (?legacy=1). A deleted legacy
  # tenant's path shows a short page: deleted, when, and by which change.
  def show
    key = Tenants::Roots.key_for(params[:name].to_s, legacy: request.path_parameters[:legacy] == "1")
    tenant = Tenant.by_key(key) or raise ActionController::RoutingError, "no tenant #{key.first(64)}"
    return render(:deleted) if (@tenant = tenant).deleted?

    load_tenant_page(tenant)
  end
end

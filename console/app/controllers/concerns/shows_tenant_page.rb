# A tenant's page (PROJECT-PAGES, TENANT-RENAME): what TenantsController#show reads, and what a refused tenant deletion
# renders again (TenantNetworksController), so the card's reason shows in place on the page it came from.
module ShowsTenantPage
  private

  # tenant: a current Tenant. deletion: the refused deletion, with its errors, for its card; else a fresh one: a new
  # tenant's (TenantDeletion), or a legacy tenant's (LegacyTenantDeletion, LEGACY-TENANT-DELETE).
  def load_tenant_page(tenant, deletion: nil)
    @page = TenantPage.new(tenant)
    params[:tab] = "settings" if deletion # where its card is
    @tenant = tenant
    @deletion = deletion || (tenant.legacy? ? LegacyTenantDeletion.new(tenant:) : TenantDeletion.new(tenant:))
    @planning = Run.where(job_type: "plan", state: %w[queued running], root: tenant.key).exists?
    sources = helpers.instance_signal_sources(@page.instances)
    @services = sources.services
    @rows = InstancesList.new(helpers.instance_rows(@page.instances, planning: @planning ? [ tenant.key ] : [], sources:)).rows.sort_by { [ _1.status.rank, _1.instance.name ] }
    @images = Image.where(ova_path: @page.instances.filter_map(&:ovf_path).uniq).index_by(&:ova_path)
  end
end

# A project's page (PROJECT-PAGES): what ProjectsController#show reads, and what a refused tenant deletion renders again
# (TenantsController), so the card's reason shows in place on the page it came from.
module ShowsProjectPage
  private

  # deletion: the refused deletion, with its errors, for its card; else a fresh one.
  def load_project_page(name, deletion: nil)
    @page = ProjectPage.new(name)
    @tenant = @page.tenant
    @deletion = deletion || (TenantDeletion.new(tenant: @tenant) if @tenant)
    @planning = Run.where(job_type: "plan", state: %w[queued running], project: name).exists?
    @rows = helpers.instance_rows(@page.instances, planning: @planning ? [ name ] : [])
                   .sort_by { [ _1.attention? ? 0 : 1, _1.instance.name ] }
    @images = Image.where(ova_path: @page.instances.filter_map(&:ovf_path).uniq).index_by(&:ova_path)
  end
end

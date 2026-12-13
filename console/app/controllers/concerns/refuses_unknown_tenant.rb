# The lists' own Tenant select (PROJECT-PAGES, TENANT-RENAME): a tenant the console doesn't know would otherwise mean
# every tenant (review R76-10), so the list says so and shows every tenant instead. A bookmark from before the rename
# names a project (?project=fleet): every project became its legacy tenant, so the list is shown filtered to that.
module RefusesUnknownTenant
  OLD_PARAM = "project".freeze

  private

  def refuse_unknown_tenant(to)
    if params[OLD_PARAM].present? && Tenants::Roots::NAME.match?(params[OLD_PARAM].to_s)
      query = request.query_parameters.except(OLD_PARAM).merge("tenant" => Tenants::Roots.key_for(params[OLD_PARAM], legacy: true))
      return redirect_to("#{request.path}?#{query.to_query}", status: :moved_permanently)
    end
    return if params[:tenant].blank? || helpers.tenant_filter

    redirect_to to, alert: "There is no tenant #{params[:tenant].to_s.first(64)}."
  end
end

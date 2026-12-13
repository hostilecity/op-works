# The console's paths from before TENANT-RENAME, kept for bookmarks (ADR 0023 point 7): each redirects (301) to the
# tenant path that replaced it, with its query string (?tab=, the lists' filters), and a POST to one of the old tenant
# actions answers 410 Gone with a link, since a form from before the rename can't be told what it meant now. Every old
# project became its legacy tenant; an old tenant path names the new tenant the rename mapped that project's tenant to.
class OldPathsController < ApplicationController
  def tenants = moved(tenants_path)

  def new_tenant = moved(new_tenant_path)

  def legacy = moved(legacy_tenant_path(params[:name]))

  def network = moved(network_path)

  # The old Create tenant form has no name: its link is the new form.
  def gone
    link = params[:name] ? helpers.link_to("Open the tenant's page", network_path) : helpers.link_to("Open Create tenant", new_tenant_path)
    render html: helpers.safe_join([ "This form is from before tenants replaced projects, so nothing was done. ", link, " and try again there." ]),
           status: :gone, layout: true
  end

  private

  # The new tenant the rename mapped the project's tenant to, else its legacy tenant: an old tenant path always meant a
  # project's ADR 0021 tenant.
  def network_path
    name = params[:name].to_s
    Tenant.current.networked.exists?(key: name) ? tenant_path(name) : legacy_tenant_path(name)
  end

  def moved(path)
    query = request.query_string.presence
    redirect_to(query ? "#{path}?#{query}" : path, status: :moved_permanently)
  end
end

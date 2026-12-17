# Overview (FR-S.6). The other areas have their own controllers; Backups is no area of its own: backups are part of the
# PostgreSQL service tab (owner, 2026-12-17).
class PagesController < ApplicationController
  include RefusesUnknownTenant

  before_action -> { refuse_unknown_tenant(root_path) }, only: :overview
  RECENT_RUNS = 5

  # Overview (P1-OVERVIEW, FR-1.4; mockup overview.html): instances by state, what waits for approval and the newest
  # runs, for the tenant its own Tenant select names (PROJECT-PAGES) or every tenant, and the newest image.
  def overview
    @tenant = tenant = helpers.tenant_filter
    runs = tenant ? Run.listed.where(root: tenant) : Run.listed
    @instances = (tenant ? Instance.current.where(tenant:) : Instance.current).to_a
    @waiting = (tenant ? ChangeRequest.where(root: tenant) : ChangeRequest.all).waiting.order(:id).to_a
    @recent = runs.order(created_at: :desc, id: :desc).limit(RECENT_RUNS)
    @capacity = Capacity.new # the whole host, whichever tenant is picked
    @newest_image = Image.built.order(built_at: :desc, id: :desc).first # images serve every tenant
  end
end

# The console's areas (FR-S.6). Until later phases give them data, each shows an empty state
# that says what will appear and which phase brings it. Overview has its own page, and Images its own (P3-BUILD).
class PagesController < ApplicationController
  include RefusesUnknownTenant

  before_action -> { refuse_unknown_tenant(root_path) }, only: :overview
  RECENT_RUNS = 5

  AREAS = {
    backups: [ "Backups", "Backup policies, runs, restore tests and offsite targets.", "Phase 5" ]
  }.freeze

  # Overview (P1-OVERVIEW, FR-1.4; mockup overview.html): instances by state, what waits for approval and the newest
  # runs, for the tenant its own Tenant select names (PROJECT-PAGES) or every tenant, and the newest image. Backups
  # wait for Phase 5.
  def overview
    @tenant = tenant = helpers.tenant_filter
    runs = tenant ? Run.listed.where(root: tenant) : Run.listed
    @instances = (tenant ? Instance.current.where(tenant:) : Instance.current).to_a
    @waiting = (tenant ? ChangeRequest.where(root: tenant) : ChangeRequest.all).waiting.order(:id).to_a
    @recent = runs.order(created_at: :desc, id: :desc).limit(RECENT_RUNS)
    @capacity = Capacity.new # the whole host, whichever tenant is picked
    @newest_image = Image.built.order(built_at: :desc, id: :desc).first # images serve every tenant
  end

  AREAS.each_key do |area|
    define_method(area) do
      @title, @what, @phase = AREAS.fetch(area)
      render :area
    end
  end
end

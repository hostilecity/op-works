# The console's areas (FR-S.6). Until later phases give them data, each shows an empty state
# that says what will appear and which phase brings it. Overview has its own page.
class PagesController < ApplicationController
  RECENT_RUNS = 5

  AREAS = {
    images: [ "Images", "The weekly hardened image builds, their gates and which one new VMs use.", "Phase 3" ],
    services: [ "Services", "The Ansible role catalog, what is installed where, and drift.", "Phase 4" ],
    backups: [ "Backups", "Backup policies, runs, restore tests and offsite targets.", "Phase 5" ]
  }.freeze

  # Overview (P1-OVERVIEW, FR-1.4; mockup overview.html): instances by state, what waits for approval and the newest
  # runs, for the project chosen in the picker or every project. Images and backups wait for Phases 3 and 5.
  def overview
    project = helpers.current_project
    runs = project ? Run.where(project:) : Run.all
    @instances = (project ? Instance.current.where(project:) : Instance.current).to_a
    @waiting = (project ? ChangeRequest.where(project:) : ChangeRequest.all).waiting.order(:id).to_a
    @recent = runs.order(created_at: :desc, id: :desc).limit(RECENT_RUNS)
    @capacity = Capacity.new # the whole host, whichever project is picked
  end

  AREAS.each_key do |area|
    define_method(area) do
      @title, @what, @phase = AREAS.fetch(area)
      render :area
    end
  end
end

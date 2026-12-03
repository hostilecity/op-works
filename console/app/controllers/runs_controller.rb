# Runs on Activity (P1-RUNS, FR-S.1; mockup run.html): the newest runs and each run's page, whose log streams live while
# the run is running. Read-only: runs are started by the features that need them (Runs.start!), never from here.
class RunsController < ApplicationController
  PER_PAGE = 50
  # A run's page shows the newest lines of its log, so a long log still loads quickly (review R71-11).
  LOG_TAIL = 2_000

  def index
    @runs = Run.order(created_at: :desc, id: :desc).limit(PER_PAGE)
  end

  def show
    @run = Run.find(params[:id])
    @lines = @run.log_lines.reorder(position: :desc).limit(LOG_TAIL).to_a.reverse
    @hidden_lines = @lines.any? ? @lines.first.position - 1 : 0
  end
end

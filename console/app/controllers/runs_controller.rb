# A run's page (P1-RUNS, ACTIVITY-CHANGES; mockup run-v2.html), whose log streams live while the run is running. Read-only:
# runs are started by the features that need them (Runs.start!), never from here. Activity lists them (ActivityController).
class RunsController < ApplicationController
  # A run's page shows the newest lines of its log, so a long log still loads quickly (review R71-12).
  LOG_TAIL = 2_000

  def show
    @run = Run.find(params[:id])
    @lines = @run.log_lines.reorder(position: :desc).limit(LOG_TAIL).to_a.reverse
    @hidden_lines = @lines.any? ? @lines.first.position - 1 : 0
  end
end

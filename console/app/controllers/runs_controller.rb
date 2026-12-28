# A run's page (P1-RUNS, ACTIVITY-CHANGES; mockup run-v2.html), whose log streams live while the run is running. Read-only:
# runs are started by the features that need them (Runs.start!), never from here. Activity lists them (ActivityController).
class RunsController < ApplicationController
  # A run's page shows the newest lines of its log, so a long log still loads quickly (review R71-12).
  LOG_TAIL = 2_000
  BEFORE = 100 # lines shown before the one asked for

  def show
    @run = Run.find(params[:id])
    @lines = @run.log_lines.reorder(position: :desc).limit(LOG_TAIL).to_a.reverse
    open_at_line
    @hidden_lines = @lines.any? ? @lines.first.position - 1 : 0
  end

  private

  # ?line=: the line a failed run's log says why at (FAILURE-WHY). One before the newest lines is shown with those around it.
  def open_at_line
    @later_lines = 0
    at = params[:line].to_s[/\A\d{1,6}\z/]&.to_i
    return unless at && @lines.any?

    if at < @lines.first.position
      @lines = @run.log_lines.where(position: (at - BEFORE)..).reorder(:position).limit(LOG_TAIL).to_a
      @later_lines = @run.log_lines.maximum(:position) - @lines.last.position
    end
    @line = at if @lines.any? { _1.position == at }
  end
end

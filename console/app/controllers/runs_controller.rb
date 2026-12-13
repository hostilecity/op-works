# Runs on Activity (P1-RUNS, P1-OVERVIEW, FR-1.4; mockups activity.html and run.html): every run, filtered by type,
# instance and state (RunList), and each run's page, whose log streams live while the run is running. Read-only: runs
# are started by the features that need them (Runs.start!), never from here.
class RunsController < ApplicationController
  include RefusesUnknownProject

  before_action -> { refuse_unknown_project(activity_path) }, only: :index
  # A run's page shows the newest lines of its log, so a long log still loads quickly (review R71-12).
  LOG_TAIL = 2_000

  def index
    query = request.query_parameters.slice(*RunList::PARAMS.map(&:to_s)).select { |_, value| value.is_a?(String) }
    # The filter form sends every field; the address keeps only the ones in use, so it stays short when bookmarked.
    return redirect_to(helpers.activity_query_path(query)) if query.any? { |_, value| value.blank? }

    @list = RunList.new(query.with_indifferent_access)
    @page = @list.page
  end

  def show
    @run = Run.find(params[:id])
    @lines = @run.log_lines.reorder(position: :desc).limit(LOG_TAIL).to_a.reverse
    @hidden_lines = @lines.any? ? @lines.first.position - 1 : 0
  end
end

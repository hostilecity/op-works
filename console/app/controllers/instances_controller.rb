# Instances (P1-IMPORT, FR-1.2; mockup instances.html): every VM in each project's Terraform root, as the project's
# latest plan saw it in git, state and vSphere. Refresh starts a read-only plan for each project (or the chosen one)
# that isn't already planning; the page reloads when a plan ends (Runs::InstanceSync).
class InstancesController < ApplicationController
  before_action :refuse_unknown_project

  def index
    @instances = Instance.current.in_project(helpers.current_project).order(:project, :name)
    @observed_at = @instances.filter_map(&:observed_at).max
    @planning = planning(projects)
    @drifted = @instances.count(&:drifted?)
  end

  # One instance (P1-DRIFT, mockup instance.html): its drift between git, state and vSphere, and its details.
  def show
    @instance = Instance.current.find(params[:id])
    @planning = planning([ @instance.project ]).any?
  end

  def refresh
    started = Runs.refresh_plans!(projects:, actor: Current.operator)
    instance = Instance.current.find_by(id: params[:instance_id]) if params[:instance_id]
    # Back where Refresh was pressed: an instance's page, Overview, or Instances.
    back = params[:from] == "overview" ? root_path(project: helpers.current_project) : instances_path(project: helpers.current_project)
    redirect_to instance || back,
                notice: started.any? ? "Planning #{started.map(&:project).to_sentence}. This page reloads when each plan ends." : "Each project is already planning."
  end

  private

  def projects = helpers.current_project ? [ helpers.current_project ] : helpers.projects

  def planning(names) = Run.where(job_type: "plan", state: %w[queued running], project: names).distinct.pluck(:project).sort

  # An unknown project in the address would otherwise mean every project (review R76-10).
  def refuse_unknown_project
    return if params[:project].blank? || helpers.current_project

    redirect_to instances_path, alert: "There is no project #{params[:project].to_s.first(64)}."
  end
end

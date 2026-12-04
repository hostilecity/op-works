# Instances (P1-IMPORT, FR-1.2; mockup instances.html): every VM in each project's Terraform root, as the project's
# latest plan saw it in git, state and vSphere. Refresh starts a read-only plan for each project (or the chosen one)
# that isn't already planning; the page reloads when a plan ends (Runs::InstanceSync).
class InstancesController < ApplicationController
  before_action :refuse_unknown_project

  def index
    @instances = Instance.current.in_project(helpers.current_project).order(:project, :name)
    @observed_at = @instances.filter_map(&:observed_at).max
    @planning = planning(projects)
  end

  def refresh
    started = (projects - planning(projects)).map do |project|
      Runs.start!(job_type: "plan", parameters: { project: }, actor: Current.operator)
    end
    redirect_to instances_path(project: helpers.current_project),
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

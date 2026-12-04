# Instances (P1-IMPORT, FR-1.2; mockup instances.html): every VM in each project's Terraform root, as the project's
# latest plan saw it in git, state and vSphere. Refresh starts a read-only plan for each project (or the chosen one)
# that isn't already planning.
class InstancesController < ApplicationController
  def index
    @instances = Instance.current.in_project(helpers.current_project).order(:project, :name).includes(:last_plan_run)
    @observed_at = @instances.filter_map(&:observed_at).max
    @planning = Run.where(job_type: "plan", state: %w[queued running]).distinct.pluck(:project)
  end

  def refresh
    projects = helpers.current_project ? [ helpers.current_project ] : helpers.projects
    busy = Run.where(job_type: "plan", state: %w[queued running], project: projects).distinct.pluck(:project)
    started = (projects - busy).map do |project|
      Runs.start!(job_type: "plan", parameters: { project: }, actor: Current.operator)
    end
    redirect_to instances_path(project: helpers.current_project),
                notice: started.any? ? "Planning #{started.map(&:project).to_sentence}. The list updates when each plan ends." : "Each project is already planning."
  end
end

# Projects (PROJECT-PAGES, FR-6.7, FR-S.7, FR-1.2; mockups projects.html and project*.html), in place of the global
# project chooser. The list: each project in config/console.yml with its tenant or Legacy, the VMs still to move off the
# legacy /24s, and the room left in each posture. A project's page: its tenant, a rail and tabs (VMs, Access, Activity,
# Backups), where a VM request starts. Read-only: every change starts from a page of its own.
class ProjectsController < ApplicationController
  include ShowsProjectPage

  def index
    @pages = Projects.vm.map { ProjectPage.new(_1) }
  end

  # Only a project in config/console.yml has a page: any other name is a 404, and nothing else is ever read as one.
  def show
    name = params[:name].to_s
    raise ActionController::RoutingError, "no project #{name.first(64)}" unless Projects.vm.include?(name)

    load_project_page(name)
  end
end

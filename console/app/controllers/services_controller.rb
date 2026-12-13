# Services (P4-INSTALL, FR-4.1, FR-4.2; mockup services.html): the catalog as main has it, where each service is
# installed, and what the latest check found on each of those instances. Installing and changing services is a change
# on an instance's page; this page reads only what the worker recorded. Its own Project select (PROJECT-PAGES) narrows
# where each is installed to one project.
class ServicesController < ApplicationController
  include RefusesUnknownProject

  before_action -> { refuse_unknown_project(services_path) }
  def index
    @project = project = helpers.project_filter
    @stored = StoredCatalog.latest
    @catalog = begin
      @stored&.catalog
    rescue ServiceCatalog::Invalid => e
      @catalog_problem = e.message
      nil
    end
    @instances = Instance.current.in_project(project).index_by { [ _1.project, _1.name ] }
    @rows = InstanceService.where(state: "generated").order(:project, :name).select { @instances.key?([ _1.project, _1.name ]) }
    @checks = ServiceCheck.latest_by_instance(projects: @rows.map(&:project).uniq, names: @rows.map(&:name).uniq)
  end
end

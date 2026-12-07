# Services (P4-INSTALL, FR-4.1, FR-4.2; mockup services.html): the catalog as main has it, where each service is
# installed, and what the latest check found on each of those instances. Installing and changing services is a change
# on an instance's page; this page reads only what the worker recorded.
class ServicesController < ApplicationController
  def index
    project = helpers.current_project
    @stored = StoredCatalog.latest
    @catalog = begin
      @stored&.catalog
    rescue ServiceCatalog::Invalid => e
      @catalog_problem = e.message
      nil
    end
    current = Instance.current.in_project(project).pluck(:project, :name).to_set
    @rows = InstanceService.where(state: "generated").order(:project, :name).select { current.include?([ _1.project, _1.name ]) }
    checks = ServiceCheck.where(project: @rows.map(&:project).uniq, name: @rows.map(&:name).uniq).order(:checked_at, :id)
    @checks = checks.index_by { [ _1.project, _1.name ] } # the latest wins
    @instances = Instance.current.where(project: @rows.map(&:project).uniq, name: @rows.map(&:name).uniq).index_by { [ _1.project, _1.name ] }
  end
end

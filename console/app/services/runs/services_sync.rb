module Runs
  # Records what main says about services (P4-INSTALL, ADR 0009) from a plan's clone, since the web app has no checkout:
  # the catalog, and each of the project's instances' services file. A catalog that doesn't check is left as it was,
  # and the plan says why; an instance's services file that doesn't check is recorded as edited, with the reason.
  class ServicesSync
    def initialize(repo:, project:, names:, commit_sha:, log:, now: Time.current)
      @repo = Pathname(repo)
      @project = project
      @names = names
      @commit_sha = commit_sha
      @log = log
      @now = now
    end

    def call
      catalog = ServiceCatalog.new(@repo)
      StoredCatalog.record!(catalog:, commit_sha: @commit_sha, now: @now)
      InstanceService.transaction do
        @names.each { record(_1, catalog) }
        InstanceService.where(project: @project).where.not(name: @names).delete_all
      end
    rescue ServiceCatalog::Invalid, Psych::Exception => e
      @log.console("The service catalog on main doesn't check, so services weren't recorded: #{e.message}")
    end

    private

    def record(name, catalog)
      path = @repo.join(Generated::ServicesFile.path_for(@project, name))
      state, services, problem = read(path, catalog)
      row = InstanceService.find_or_initialize_by(project: @project, name:)
      row.update!(state:, services:, problem:, commit_sha: @commit_sha, synced_at: @now)
    end

    def read(path, catalog)
      return [ "none", {}, nil ] unless path.file?

      [ "generated", Generated::ServicesFile.read(path.read, catalog:), nil ]
    rescue ServiceCatalog::Invalid, Psych::Exception => e
      [ "edited", {}, e.message.first(500) ]
    end
  end
end

# Activity's runs (P1-OVERVIEW, FR-1.4; mockup activity.html): every run, newest first, filtered by type, instance and
# state, and by project, each a select in its filter card (PROJECT-PAGES). Built from query parameters, so every view can be bookmarked. A value
# that isn't one the console knows is ignored, and the filter shows Any.
#
# instance is "project/name", unique across projects. A plan checks every instance in its project (P1-DRIFT), so an
# instance's runs are the ones naming it (parameters.instance, with later phases) and its project's plans.
#
# Read-only: this only ever reads Run. Pages are keyset ranges on (created_at, id), newest first (Keyset).
class RunList
  PER_PAGE = 50
  PARAMS = %i[type instance state project before after].freeze
  # Runs about one instance and not its whole project (P2 onwards); a plan covers the whole project.
  PROJECT_WIDE = %w[plan].freeze

  attr_reader :type, :instance, :state, :project

  def initialize(params = {}, instances: Instance.current)
    @project = Projects.vm.include?(params[:project]) ? params[:project] : nil
    @type = Runs.job_classes.key?(params[:type]) ? params[:type] : nil
    @state = Run::STATES.include?(params[:state]) ? params[:state] : nil
    @instances = (project ? instances.where(project:) : instances).order(:project, :name)
    @instance = instance_options.to_h.key(params[:instance]) && params[:instance]
    @keyset = Keyset.new(scope, column: :created_at, per_page: PER_PAGE, before: params[:before], after: params[:after])
  end

  delegate :page, to: :@keyset

  # Project is one of the card's own filters (PROJECT-PAGES), so it counts, and Clear clears it too.
  def filtered? = filter_params.any?

  # The filters in use, for links that keep them (pages).
  def filter_params = { type:, instance:, state:, project: }.compact

  # [label, "project/name"] for the Instance filter: the instances in the chosen project, or in every project.
  def instance_options
    @instance_options ||= @instances.pluck(:project, :name).map do |project, name|
      [ self.project ? name : "#{name} (#{project})", "#{project}/#{name}" ]
    end
  end

  # Every matching run, in no particular order.
  def scope
    scope = Run.all
    scope = scope.where(project:) if project
    scope = scope.where(job_type: type) if type
    scope = scope.where(state:) if state
    if instance
      project, name = instance.split("/", 2)
      scope = scope.where(project:).where("runs.job_type IN (?) OR runs.parameters ->> 'instance' = ?", PROJECT_WIDE, name)
    end
    scope
  end
end

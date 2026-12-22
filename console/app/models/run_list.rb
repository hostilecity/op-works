# Activity's runs (ACTIVITY-CHANGES, P1-OVERVIEW, FR-1.4; mockup activity-v2-other.html), newest first: those that belong
# to no change, or, with show=every, every run. Filtered by type, instance and state, and by tenant, each a select in its
# filter bar (PROJECT-PAGES, TENANT-RENAME).
#
# A plan checks every instance in its root (P1-DRIFT), so an instance's runs are the ones naming it (parameters.instance,
# with later phases) and its root's plans.
#
# Read-only: this only ever reads Run. Pages are keyset ranges on (created_at, id), newest first (Keyset).
class RunList
  include ActivityFilters

  PARAMS = %i[show type instance state tenant before after].freeze
  EVERY = "every".freeze
  # Runs about one instance and not its whole root (P2 onwards); a plan covers the whole root.
  ROOT_WIDE = %w[plan].freeze

  attr_reader :type, :state

  def initialize(params = {}, instances: Instance.current)
    filter_place(params, instances)
    @every = params[:show] == EVERY
    @type = params[:type].presence_in(Runs.job_classes.keys)
    @state = params[:state].presence_in(Run::STATES)
    @keyset = Keyset.new(scope, column: :created_at, per_page: PER_PAGE, before: params[:before], after: params[:after])
  end

  def every? = @every

  def page = (@page ||= @keyset.page)

  def titles = (@titles ||= RunTitle.for(page.records))

  # The filters in use, for links that keep them (pages).
  def filter_params = { show: (EVERY if every?), type:, instance:, state:, tenant: }.compact

  # Every matching run, in no particular order. The system's scheduled reads are left out while queued, running
  # or once succeeded (Run.listed, owner 2026-12-17, FR-1.4): each VM's tab links its own.
  def scope
    scope = every? ? Run.listed : Run.listed.apart
    scope = scope.where(root: tenant) if tenant
    scope = scope.where(job_type: type) if type
    scope = scope.where(state:) if state
    if instance
      key, name = instance_key
      scope = scope.where(root: key).where("runs.job_type IN (?) OR runs.parameters ->> 'instance' = ?", ROOT_WIDE, name)
    end
    scope
  end

  # [how many runs that belong to no change were started today (UTC), how many of them failed], for the foot of Changes.
  def self.today(tenant: nil)
    runs = Run.listed.apart.where(created_at: Time.current.utc.beginning_of_day..)
    runs = runs.where(root: tenant) if tenant
    runs.pick(Arel.sql("COUNT(*)"), Arel.sql("COUNT(*) FILTER (WHERE runs.state = 'failed')"))
  end
end

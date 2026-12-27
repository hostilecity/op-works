# Activity's runs (ACTIVITY-CHANGES, P1-OVERVIEW, FR-1.4; mockup activity-v3.html), newest first: those that belong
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
  # Queued or running, which the list's first row offers beside All and Didn't finish (NEW-LOOK).
  UNDER_WAY = "under_way".freeze
  SEGMENTS = { UNDER_WAY => "Under way", "failed" => "Didn't finish" }.freeze
  STATES = { UNDER_WAY => %w[queued running] }.merge(Run::STATES.index_with { _1 }).freeze
  # Runs about one instance and not its whole root (P2 onwards); a plan covers the whole root.
  ROOT_WIDE = %w[plan].freeze

  attr_reader :type, :state

  def initialize(params = {}, instances: Instance.current)
    filter_place(params, instances)
    @every = params[:show] == EVERY
    @type = params[:type].presence_in(Runs.job_classes.keys)
    @state = params[:state].presence_in(STATES.keys)
    @keyset = Keyset.new(scope, column: :created_at, per_page: PER_PAGE, before: params[:before], after: params[:after])
  end

  def every? = @every

  def page = (@page ||= @keyset.page)

  def titles = (@titles ||= RunTitle.for(page.records))

  # The filters in use, for links that keep them (pages).
  def filter_params = { show: (EVERY if every?), type:, instance:, state:, tenant: }.compact

  # How many runs each segment has, under the other filters.
  def counts = (@counts ||= SEGMENTS.keys.index_with { |state| placed.where(state: STATES.fetch(state)).count })

  # Every matching run, in no particular order.
  def scope = state ? placed.where(state: STATES.fetch(state)) : placed

  # Under every filter but the state. The system's scheduled reads are left out while queued, running or once succeeded
  # (Run.listed, owner 2026-12-17, FR-1.4): each VM's tab links its own.
  def placed
    scope = every? ? Run.listed : Run.listed.apart
    scope = scope.where(root: tenant) if tenant
    scope = scope.where(job_type: type) if type
    if instance
      key, name = instance_key
      scope = scope.where(root: key).merge(InstanceNames.new.spans(key, name).map { of_name(_1) }.reduce(Run.where(job_type: ROOT_WIDE), :or))
    end
    scope
  end

  # The runs that name it by one of its names, while that was its own.
  def of_name(span)
    named = Run.where("runs.parameters ->> 'instance' = ?", span.name)
    named = named.where("runs.created_at > ?", span.after.at) if span.after
    span.before ? named.where(created_at: ..span.before.at) : named
  end

  # [how many runs that belong to no change were started today, the reader's day, how many of them failed], for the foot of Changes.
  def self.today(tenant: nil)
    runs = Run.listed.apart.where(created_at: Time.current.in_time_zone(Current.zone).beginning_of_day..)
    runs = runs.where(root: tenant) if tenant
    runs.pick(Arel.sql("COUNT(*)"), Arel.sql("COUNT(*) FILTER (WHERE runs.state = 'failed')"))
  end
end

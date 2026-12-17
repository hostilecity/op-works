# Activity's runs (P1-OVERVIEW, FR-1.4; mockup activity.html): every run, newest first, filtered by type, instance and
# state, and by tenant, each a select in its filter card (PROJECT-PAGES, TENANT-RENAME). Built from query parameters, so
# every view can be bookmarked. A value that isn't one the console knows is ignored, and the filter shows Any.
#
# instance is "<tenant key>/name" (legacy/fleet/web), unique across tenants. A plan checks every instance in its root
# (P1-DRIFT), so an instance's runs are the ones naming it (parameters.instance, with later phases) and its root's plans.
#
# Read-only: this only ever reads Run. Pages are keyset ranges on (created_at, id), newest first (Keyset).
class RunList
  PER_PAGE = 50
  PARAMS = %i[type instance state tenant before after].freeze
  # Runs about one instance and not its whole root (P2 onwards); a plan covers the whole root.
  ROOT_WIDE = %w[plan].freeze

  attr_reader :type, :instance, :state, :tenant

  def initialize(params = {}, instances: Instance.current)
    @tenant = Tenants::Roots.tenants.include?(params[:tenant]) ? params[:tenant] : nil
    @type = Runs.job_classes.key?(params[:type]) ? params[:type] : nil
    @state = Run::STATES.include?(params[:state]) ? params[:state] : nil
    @instances = (tenant ? instances.where(tenant:) : instances).order(:tenant, :name)
    @instance = instance_options.to_h.key(params[:instance]) && params[:instance]
    @keyset = Keyset.new(scope, column: :created_at, per_page: PER_PAGE, before: params[:before], after: params[:after])
  end

  delegate :page, to: :@keyset

  # Tenant is one of the card's own filters (PROJECT-PAGES), so it counts, and Clear clears it too.
  def filtered? = filter_params.any?

  # The filters in use, for links that keep them (pages).
  def filter_params = { type:, instance:, state:, tenant: }.compact

  # [label, "<tenant key>/name"] for the Instance filter: the instances in the chosen tenant, or in every tenant.
  def instance_options
    @instance_options ||= @instances.pluck(:tenant, :name).map do |tenant, name|
      [ self.tenant ? name : "#{name} (#{Tenants::Roots.label(tenant)})", "#{tenant}/#{name}" ]
    end
  end

  # Every matching run, in no particular order. The system's scheduled reads are left out while queued, running
  # or once succeeded (Run.listed, owner 2026-12-17, FR-1.4): each VM's tab links its own.
  def scope
    scope = Run.listed
    scope = scope.where(root: tenant) if tenant
    scope = scope.where(job_type: type) if type
    scope = scope.where(state:) if state
    if instance
      key, _, name = instance.rpartition("/")
      scope = scope.where(root: key).where("runs.job_type IN (?) OR runs.parameters ->> 'instance' = ?", ROOT_WIDE, name)
    end
    scope
  end
end

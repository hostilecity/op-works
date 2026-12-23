# The filters Activity's two lists share (ACTIVITY-CHANGES, FR-1.4): a tenant and an instance of it, from the query
# parameters, so every view can be bookmarked. A value the console doesn't know is ignored, and the filter shows Any.
# instance is "<tenant key>/name" (legacy/fleet/web), unique across tenants.
module ActivityFilters
  PER_PAGE = 50

  attr_reader :tenant, :instance

  # [label, "<tenant key>/name"] for the Instance filter: the instances in the chosen tenant, or in every tenant.
  def instance_options
    @instance_options ||= @instances.pluck(:tenant, :name).map do |tenant, name|
      [ self.tenant ? name : "#{name} (#{Tenants::Roots.label(tenant)})", "#{tenant}/#{name}" ]
    end
  end

  # Tenant is one of the card's own filters (PROJECT-PAGES), so it counts, and Clear clears it too.
  def filtered? = filter_params.any?

  private

  def filter_place(params, instances)
    @tenant = params[:tenant].presence_in(Tenants::Roots.tenants)
    @instances = (tenant ? instances.where(tenant:) : instances).order(:tenant, :name)
    known = instance_options.map(&:last)
    @instance = params[:instance].presence_in(known) || renamed_since(params[:instance].to_s)&.then { _1.presence_in(known) }
  end

  # A link from before a rename leads to the instance under the name it has now.
  def renamed_since(instance)
    tenant, _, name = instance.rpartition("/")
    "#{tenant}/#{InstanceNames.new.now(tenant, name, since: Time.zone.at(0))}"
  end

  # [the instance's tenant, its name].
  def instance_key = instance.rpartition("/").values_at(0, 2)
end

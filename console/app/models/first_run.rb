# A new console's setup, in the order to do it (FIRST-RUN, FR-1.4; mockup first-run.html): the Overview's place until the
# first instance runs, and what other pages say is missing meanwhile. Read from what the console has recorded, in a few
# queries whatever there is.
#
# It is over for good once any instance was seen to exist (instances.first_in_state_at), so instances that are all off,
# all retired or that a plan failed to read never bring it back.
class FirstRun
  # purpose: what it is for. first: what another page says to do before it can be used.
  Step = Data.define(:key, :label, :purpose, :first)
  # What a step that isn't done is at: kind and words as list_status takes them; record: what it is about, or nil.
  Now = Data.define(:kind, :words, :record) do
    def initialize(kind:, words:, record: nil) = super
  end

  provider = ->(key, first, label: nil) { Integrations::Catalog.fetch(key).then { Step.new(key:, label: label || _1.label, purpose: _1.purpose, first: "Set up #{first} first") } }
  STEPS = [
    # The person's own, first: saving any connection asks for its code (UX-CONSISTENCY).
    Step.new(key: "authenticator", label: "Your authenticator app", purpose: "Its codes confirm what matters", first: "Set up your authenticator app first"),
    provider.("vsphere", "the ESXi host"), provider.("github_app", "GitHub"), provider.("state_bucket", "the state bucket"), provider.("cloudflare", "Cloudflare"),
    provider.("vm_access", "instance access", label: "Instance access"),
    Step.new(key: "totals", label: "Host totals", purpose: "How much room there is", first: "Set the host's totals first"),
    Step.new(key: "image", label: "First image", purpose: "What instances are made from", first: "Build an image first"),
    provider.("opnsense", "OPNsense"), provider.("vsphere_network", "ESXi host networking"),
    Step.new(key: "tenant", label: "First tenant", purpose: "A network for its instances", first: "Create a tenant first"),
    Step.new(key: "instance", label: "First instance", purpose: nil, first: nil)
  ].freeze

  # What each page needs done before it can be used.
  NEEDS = {
    refresh: Runs::TerraformWork::NEEDED,
    image: Runs::ImageBuildJob::NEEDED,
    tenant: Runs::TerraformWork::NEEDED | Runs::TerraformWork::NETWORK_NEEDED | Runs::TerraformWork::HOST_NEEDED,
    instance: STEPS.map(&:key) - %w[authenticator instance]
  }.freeze

  def self.over? = Instance.where.not(first_in_state_at: nil).exists?

  # The first step left of those that what needs, or nil, as ever once setup is over.
  def self.missing(what) = new.missing(what)

  def over? = defined?(@over) ? @over : (@over = self.class.over?)

  def missing(what) = (STEPS.find { NEEDS.fetch(what).include?(_1.key) && !done?(_1) } unless over?)

  def steps = STEPS

  def done_count = STEPS.count { done?(_1) }

  # The first that is left.
  def next_step = STEPS.find { !done?(_1) }

  def done?(step)
    case step.key
    when "authenticator" then authenticator?
    when "totals" then totals?
    when "image" then image?
    when "tenant" then tenants.any? { _1.ready? && _1.root_written? }
    when "instance" then over?
    else connected?(integrations.fetch(step.key))
    end
  end

  # What a step that is left is at, or nil when nothing of it was started.
  def now(step) = (@now ||= {}).fetch(step.key) { @now[step.key] = read_now(step) }

  private

  def read_now(step)
    case step.key
    when "authenticator", "totals" then nil
    when "image" then image_now
    when "tenant" then tenant_now
    when "instance" then instance_now
    else integration_now(integrations.fetch(step.key))
    end
  end

  def integrations = (@integrations ||= Integration.all_providers.index_by(&:provider))

  def tenants = (@tenants ||= Tenant.current.networked.ordered.includes(:change_request, :assign_change_request).to_a)

  def authenticator? = defined?(@authenticator) ? @authenticator : (@authenticator = SecondFactor.exists?(operator: Current.operator))

  def totals? = defined?(@totals) ? @totals : (@totals = HostCapacity.current.present?)

  def image? = defined?(@image) ? @image : (@image = VmRequest.image_set?)

  # Its last test passed, or what it failed on is over.
  def connected?(integration) = integration.last_result.in?(%i[passed expiring]) || (integration.last_result == :failed && integration.worked_since_test?)

  def integration_now(integration)
    case integration.last_result
    when :checking then Now.new(kind: :run, words: "Testing")
    when :failed then Now.new(kind: :bad, words: "Its test failed")
    when :untested then Now.new(kind: :warn, words: "Not tested yet")
    end
  end

  def image_now
    build = Run.where(job_type: "image_build").order(:id).last
    return Now.new(kind: :run, words: build.running? ? "Building now" : "Queued", record: build) if build && !build.finished?

    built = Image.built.current.where(promoted_at: nil).newest_first.find(&:candidate?)
    return Now.new(kind: :wait, words: "Built: ready to promote", record: built) if built

    Now.new(kind: :bad, words: "Last build failed", record: build) if build&.state == "failed"
  end

  # The change that makes it, or the step on the tenant's page that only the owner can take.
  def tenant_now
    tenant = tenants.first or return
    change = [ tenant.assign_change_request, tenant.change_request ].compact.first
    return change_now(change) if change && !change.applied?

    by_hand = tenant.state == "awaiting_assignment" || tenant.ready?
    Now.new(kind: by_hand ? :wait : :run, words: by_hand ? "Needs you" : "Being created", record: tenant)
  end

  # The newest request, whatever became of it, unless it was rejected or closed.
  def instance_now
    change = ChangeRequest.where(kind: "request").where.not(state: %w[rejected superseded]).order(:id).last or return
    change.applied? ? Now.new(kind: :run, words: "Starting", record: change) : change_now(change)
  end

  def change_now(change)
    kind, words = ChangePage.for([ change ]).sole.brief
    Now.new(kind: { "" => :wait }.fetch(kind, kind.to_sym), words:, record: change)
  end
end

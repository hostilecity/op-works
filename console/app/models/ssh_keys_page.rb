# Settings, SSH keys (SSH-KEYS; mockup keys-settings.html): who can sign in to the instances, as was last read on each. The keys on
# every instance are those main lists and the console's own; a deploy key is on its tenant's. A key that is none of those was
# added by hand, or is what an instance kept from the tenant it was in.
class SshKeysPage
  # A key and the instances it should be on. on: has it. missing: hasn't. unread: nobody knows now (Instance#ssh_keys_unknown).
  Row = Data.define(:name, :fingerprint, :instances, :elsewhere, :tenant, :key) do
    def initialize(tenant: nil, key: nil, elsewhere: [], **) = super

    def on = (instances - unread).select { _1.opened_by?(fingerprint) }

    def missing = instances - unread - on

    def unread = instances.select(&:ssh_keys_unknown)

    # Those where every line with it has options.
    def limited = on.select { |instance| instance.ssh_keys.any? { _1["fingerprint"] == fingerprint && _1["limited"] } }
  end

  # Another key on an instance. tenant: whose deploy key it is, or nil for one added by hand.
  Extra = Data.define(:instance, :name, :fingerprint, :limited, :tenant)

  def instances = @instances ||= Instance.current.where(in_git: true, in_state: true).order(:name).to_a

  def everywhere
    [ *SshKey.personal.map { Row.new(name: _1.name, fingerprint: _1.fingerprint, instances:, key: _1) },
      *(Row.new(name: "Console", fingerprint: console, instances:) if console) ]
  end

  def addable? = SshKey.addable?

  # The open change that adds one to them, or nil.
  def adding = @adding ||= SshKey.adding_change

  def deploy = deploy_keys.map { |key| Row.new(name: key.tenant, fingerprint: key.fingerprint, tenant: tenants[key.tenant], instances: instances.select { _1.tenant == key.tenant }, elsewhere: elsewhere(key)) }

  # What opens an instance beside the keys that belong there, by instance. Only where its keys were read: what it was made with
  # says nothing of a line added since.
  def extras(of = instances)
    of.select(&:ssh_keys_read_at).flat_map do |instance|
      Array(instance.ssh_keys).filter_map do |key|
        next if belongs?(key["fingerprint"], instance)

        Extra.new(instance:, name: key["name"], fingerprint: key["fingerprint"], limited: key["limited"], tenant: deploy_keys.find { _1.fingerprint == key["fingerprint"] }&.tenant)
      end
    end
  end

  def by_hand = extras.reject(&:tenant)

  # Those whose keys nobody knows now.
  def unread = instances.select(&:ssh_keys_unknown)

  # The oldest of the other reads, or nil before the first.
  def read_at = (instances - unread).filter_map(&:ssh_keys_read_at).min

  def reading? = Run.where(job_type: "ssh_keys_read", state: %w[queued running]).exists?

  private

  def console = (@console ||= Integrations::InstanceAccess.current)

  def deploy_keys = @deploy_keys ||= SshKey.deploy.order(:tenant).to_a

  def tenants = @tenants ||= Tenant.current.networked.index_by(&:key)

  def common = @common ||= [ console, *SshKey.personal.pluck(:fingerprint) ].compact

  def belongs?(fingerprint, instance) = common.include?(fingerprint) || deploy_keys.any? { _1.tenant == instance.tenant && _1.fingerprint == fingerprint }

  def elsewhere(key) = instances.select { _1.tenant != key.tenant && _1.opened_by?(key.fingerprint) }
end

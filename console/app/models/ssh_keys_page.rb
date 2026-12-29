# Settings, SSH keys (SSH-KEYS; mockup keys-settings.html): who can sign in to the instances, as was last read on each. The keys on
# every instance are those main lists and the console's own; a deploy key is one instance's. A key that is none of those was added by
# hand.
class SshKeysPage
  # A key and the instances it should be on. on: has it. missing: hasn't. unread: nobody knows now (Instance#ssh_keys_unknown).
  # instance: whose deploy key it is, nil for one that is on every instance. key: that one's record (SshKey), nil for the console's own. olds:
  # those it took the place of (Rotate), while an instance is known to have one still (RemovedSshKey). rotation: of the console's own key
  # (ConsoleKeyRotation), or nil.
  Row = Data.define(:name, :fingerprint, :instances, :instance, :key, :olds, :rotation) do
    def initialize(instance: nil, key: nil, olds: [], rotation: nil, **) = super

    def on = (instances - unread).select { _1.opened_by?(fingerprint) }

    def missing = instances - unread - on

    def unread = instances.select(&:ssh_keys_unknown)

    # The instances where an old one is still in its place.
    def swapping = olds.flat_map(&:on).uniq.sort_by(&:name)

    def both? = rotation ? olds.any? : swapping.any?

    # Those where every line with it has options.
    def limited = on.select { |instance| instance.ssh_keys.any? { _1["fingerprint"] == fingerprint && _1["limited"] } }
  end

  # The console's key that is being replaced.
  Old = Data.define(:fingerprint)

  # A key on an instance that was added by hand.
  Extra = Data.define(:instance, :name, :fingerprint, :limited)

  def instances = @instances ||= Instance.current.where(in_git: true, in_state: true).order(:name).to_a

  def everywhere
    [ *SshKey.personal.map { |key| Row.new(name: key.name, fingerprint: key.fingerprint, instances:, key:, olds: taken_off.select { _1.name == key.name }) },
      *console_row ]
  end

  def addable? = SshKey.addable?

  # The open change of their list, or nil: none is added or removed meanwhile.
  def changing = @changing ||= SshKey.list_change

  # The one that adds a key, or nil.
  def adding = (changing unless changing&.removes_common_key? || changing&.rotates_key)

  def rotation = (@rotation ||= ConsoleKeyRotation.current)

  # Those where the console's key is to be added by hand after a rotation: it went on without them, or they were put back to before it.
  def shut_out = @shut_out ||= ConsoleKeyRotation.shut_out.sort_by(&:name)

  # Those that were taken off every instance, while one is known to have it still. One that another took the place of is in that one's row.
  def removed = @removed ||= SshKey.personal.pluck(:name).then { |names| taken_off.reject { names.include?(_1.name) } }

  def taken_off = @taken_off ||= RemovedSshKey.order(:name).select { _1.on.any? }

  # One that was taken off is there until it is known to be off.
  def deploy
    instances.select { _1.deploy_key || _1.deploy_key_owed? }.map { |instance| Row.new(name: instance.name, fingerprint: instance.deploy_key&.fetch("fingerprint") || instance.old_deploy_keys.last, instances: [ instance ], instance:) }
  end

  # What opens an instance beside the keys that belong there, by instance. Only where its keys were read: what it was made with
  # says nothing of a line added since.
  def extras(of = instances)
    of.select(&:ssh_keys_read_at).flat_map do |instance|
      Array(instance.ssh_keys).filter_map do |key|
        next if belongs?(key["fingerprint"], instance)

        Extra.new(instance:, name: key["name"], fingerprint: key["fingerprint"], limited: key["limited"])
      end
    end
  end

  # Those whose keys nobody knows now.
  def unread = instances.select(&:ssh_keys_unknown)

  # The oldest of the other reads, or nil before the first.
  def read_at = (instances - unread).filter_map(&:ssh_keys_read_at).min

  def reading? = Run.where(job_type: "ssh_keys_read", state: %w[queued running]).exists?

  private

  # While both of its keys are on instances, both.
  def console_row
    return [ Row.new(name: "Console", fingerprint: rotation.new_fingerprint, instances:, olds: [ Old.new(rotation.old_fingerprint) ], rotation:) ] if rotation&.new_fingerprint && %w[putting switched clearing].include?(rotation.state)

    console ? [ Row.new(name: "Console", fingerprint: console, instances:, rotation:) ] : []
  end

  def console = (@console ||= Integrations::InstanceAccess.current)

  def common = @common ||= [ console, *ConsoleKeyRotation.fingerprints, *SshKey.personal.pluck(:fingerprint), *RemovedSshKey.pluck(:fingerprint) ].compact

  def belongs?(fingerprint, instance) = common.include?(fingerprint) || instance.deploy_key&.fetch("fingerprint") == fingerprint || instance.old_deploy_keys.include?(fingerprint)
end

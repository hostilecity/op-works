# What the host has reserved, and whether a request fits (P2-SIZES, FR-2.1; mockup sizes.html). Every current instance
# counts, running or stopped: its size as vSphere last reported it, or for one not created yet, as its instance file
# declares. So does every current volume, attached or not (Volume.reserved). A request that would pass a total is refused;
# one that would pass 80% of a total fits with a warning. Request a VM (P2-REQUEST), Resize (P2-RESIZE), and Add and Grow
# volume (QA-VOLUME-CAPACITY) run check; Settings and Overview show usage.
class Capacity
  WARN_AT = 0.8
  Use = Data.define(:resource, :label, :unit, :reserved, :total) do
    def percent = total&.positive? ? (reserved * 100.0 / total).round : nil

    # Past 80% of the total: amber on the meter, and the same test check warns with (review R86-2).
    def warn? = !total.nil? && reserved > total * WARN_AT
  end
  # status: :fits, :warn (fits, past 80%), :refused (over a total) or :unset (no host totals yet). messages: what to show.
  # past: what would pass 80%, each as "27 of 32 GB memory", for the Resize dialog. short: each total passed, or 80% of
  # one, in a sentence or two, for Request instance.
  Result = Data.define(:status, :messages, :past, :short) do
    def initialize(status:, messages:, past: [], short: []) = super

    def allowed? = %i[fits warn].include?(status)
  end
  LABELS = { vcpus: [ "vCPU", "" ], memory_gb: [ "Memory", " GB" ], disk_gb: [ "Disk", " GB" ] }.freeze
  WORDS = { vcpus: "vCPU", memory_gb: "GB memory", disk_gb: "GB disk" }.freeze

  def initialize(host: HostCapacity.current, instances: Instance.current, volumes: Volume.current)
    @host = host
    @instances = instances
    @volumes = volumes
  end

  def host_set? = !@host.nil?

  def instance_count = @instances.count

  def volume_count = volumes.size

  # One Use per resource, totals nil until the host's totals are set.
  def usage
    @usage ||= begin
      cpus, memory_mb, disk = @instances.pick(Arel.sql("COALESCE(SUM(num_cpus), 0), COALESCE(SUM(memory_mb), 0), COALESCE(SUM(disk_gb), 0)"))
      reserved = { vcpus: cpus.to_i, memory_gb: (memory_mb.to_i / 1024.0).round(1), disk_gb: disk.to_i + volumes.values.compact.sum }
      LABELS.map { |resource, (label, unit)| Use.new(resource:, label:, unit:, reserved: tidy(reserved[resource]), total: @host&.public_send(resource)) }
    end
  end

  # Whether adding vcpus, memory_gb and disk_gb fits. releasing: what the request gives back (a resize's current size,
  # P2-RESIZE), as { vcpus:, memory_gb:, disk_gb: }. Only a resource the request adds to can refuse it or warn: a host
  # already over a total (its total lowered later) still takes a request that shrinks or doesn't touch it (review R86-1).
  def check(vcpus:, memory_gb:, disk_gb:, releasing: {})
    return Result.new(status: :unset, messages: [ "Requests are refused until the host's totals are set in Settings → Sizes and capacity." ]) unless host_set?

    adding = { vcpus:, memory_gb:, disk_gb: }
    net = usage.to_h { |use| [ use, tidy(adding.fetch(use.resource) - releasing.fetch(use.resource, 0)) ] }
    after = usage.to_h { |use| [ use, tidy(use.reserved + net[use]) ] }
    growing = after.select { |use, _| net[use].positive? }
    over = growing.select { |use, value| value > use.total }
    summary = summary(net)
    if over.any?
      Result.new(status: :refused, messages: [ summary ] + over.map { |use, value|
        "#{use.label} would need #{value}#{use.unit}: #{use.reserved} reserved + #{net[use]} requested, over the host's #{use.total}#{use.unit} by #{tidy(value - use.total)}#{use.unit}."
      }, short: over.map { |use, value| "#{use.label} would need #{value}#{use.unit}. The host has #{use.total}#{use.unit}." })
    elsif (high = growing.select { |use, value| use.with(reserved: value).warn? }).any?
      reached = high.map { |use, value| "#{use.label} would reach #{value} of #{use.total}#{use.unit} (#{(value * 100.0 / use.total).round}%)." }
      Result.new(status: :warn, messages: [ summary ] + reached, short: reached,
                 past: high.map { |use, value| "#{value} of #{use.total} #{WORDS.fetch(use.resource)}" })
    else
      Result.new(status: :fits, messages: [ "#{summary.delete_suffix('.')}: " + after.map { |use, value| "#{use.label.downcase.sub('vcpu', 'vCPU')} #{value} of #{use.total}#{use.unit}" }.join(", ") + "." ])
    end
  end

  private

  def volumes = (@volumes_by_path ||= Volume.reserved(@volumes))

  # "Adds 1 vCPU, 2 GB memory, 40 GB disk." with what the request adds net; what it gives back reads as "frees".
  def summary(net)
    adds = net.select { |_, value| value.positive? }.map { |use, value| "#{value} #{WORDS.fetch(use.resource)}" }
    frees = net.select { |_, value| value.negative? }.map { |use, value| "#{-value} #{WORDS.fetch(use.resource)}" }
    parts = [ ("Adds #{adds.join(', ')}" if adds.any?), ("#{adds.any? ? 'frees' : 'Frees'} #{frees.join(', ')}" if frees.any?) ].compact
    parts.empty? ? "Adds nothing." : "#{parts.join('; ')}."
  end

  # 19.0 reads as 19; 19.5 stays.
  def tidy(number) = number.to_f == number.to_i ? number.to_i : number.to_f.round(1)
end

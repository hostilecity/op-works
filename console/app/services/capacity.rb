# What the host has reserved, and whether a request fits (P2-SIZES, FR-2.1; mockup sizes.html). Every current instance
# counts, running or stopped: its size as vSphere last reported it, or for one not created yet, as its instance file
# declares. A request that would pass a total is refused; one that would pass 80% of a total fits with a warning.
# Request a VM (P2-REQUEST) and Resize (P2-RESIZE) run check; Settings and Overview show usage.
class Capacity
  WARN_AT = 0.8
  Use = Data.define(:resource, :label, :unit, :reserved, :total) do
    def percent = total&.positive? ? (reserved * 100.0 / total).round : nil
  end
  # status: :fits, :warn (fits, past 80%), :refused (over a total) or :unset (no host totals yet). messages: what to show.
  Result = Data.define(:status, :messages) do
    def allowed? = %i[fits warn].include?(status)
  end
  LABELS = { vcpus: [ "vCPU", "" ], memory_gb: [ "Memory", " GB" ], disk_gb: [ "Disk", " GB" ] }.freeze

  def initialize(host: HostCapacity.current, instances: Instance.current)
    @host = host
    @instances = instances
  end

  def host_set? = !@host.nil?

  def instance_count = @instances.count

  # One Use per resource, totals nil until the host's totals are set.
  def usage
    @usage ||= begin
      cpus, memory_mb, disk = @instances.pick(Arel.sql("COALESCE(SUM(num_cpus), 0), COALESCE(SUM(memory_mb), 0), COALESCE(SUM(disk_gb), 0)"))
      reserved = { vcpus: cpus.to_i, memory_gb: (memory_mb.to_i / 1024.0).round(1), disk_gb: disk.to_i }
      LABELS.map { |resource, (label, unit)| Use.new(resource:, label:, unit:, reserved: tidy(reserved[resource]), total: @host&.public_send(resource)) }
    end
  end

  # Whether adding vcpus, memory_gb and disk_gb fits. releasing: what the request gives back (a resize's current size,
  # P2-RESIZE), as { vcpus:, memory_gb:, disk_gb: }.
  def check(vcpus:, memory_gb:, disk_gb:, releasing: {})
    return Result.new(status: :unset, messages: [ "Requests are refused until the host's totals are set in Settings → Sizes and capacity." ]) unless host_set?

    adding = { vcpus:, memory_gb:, disk_gb: }
    after = usage.to_h { |use| [ use, tidy(use.reserved + adding.fetch(use.resource) - releasing.fetch(use.resource, 0)) ] }
    over = after.select { |use, value| value > use.total }
    added = "Adds #{adding[:vcpus]} vCPU, #{adding[:memory_gb]} GB memory, #{adding[:disk_gb]} GB disk."
    if over.any?
      Result.new(status: :refused, messages: [ added ] + over.map { |use, value|
        "#{use.label} would need #{value}#{use.unit}: #{use.reserved} reserved + #{tidy(adding.fetch(use.resource) - releasing.fetch(use.resource, 0))} requested, " \
          "over the host's #{use.total}#{use.unit} by #{tidy(value - use.total)}#{use.unit}."
      })
    elsif (high = after.select { |use, value| value > use.total * WARN_AT }).any?
      Result.new(status: :warn, messages: [ added ] + high.map { |use, value| "#{use.label} would reach #{value} of #{use.total}#{use.unit} (#{(value * 100.0 / use.total).round}%)." })
    else
      Result.new(status: :fits, messages: [ "#{added.delete_suffix('.')}: " + after.map { |use, value| "#{use.label.downcase.sub('vcpu', 'vCPU')} #{value} of #{use.total}#{use.unit}" }.join(", ") + "." ])
    end
  end

  private

  # 19.0 reads as 19; 19.5 stays.
  def tidy(number) = number.to_f == number.to_i ? number.to_i : number.to_f.round(1)
end

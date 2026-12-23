# The size fields Request a VM and Resize share (P2-REQUEST, P2-RESIZE-RETIRE): a size from the catalog or "custom", with
# vCPU, memory and disk typed for a custom one only: what was typed before another size was picked counts for nothing
# (owner, 2026-12-23). The including class declares the attributes size, vcpus, memory_gb and disk_gb, and says what disk
# a catalog size has (default_disk_gb).
module SizeFields
  extend ActiveSupport::Concern

  CUSTOM = "custom".freeze
  RANGES = { vcpus: 1..256, memory_gb: 1..4096, disk_gb: 1..65_536 }.freeze

  def instance_type = size.to_s.match?(/\A\d{1,18}\z/) ? InstanceType.find_by(id: size) : nil

  def custom? = size == CUSTOM

  # The size asked for: the catalog size's, or what was typed.
  def resources
    type = instance_type
    { vcpus: custom? ? vcpus : type&.vcpus, memory_gb: custom? ? memory_gb : type&.memory_gb, disk_gb: custom? ? disk_gb : default_disk_gb(type) }
  end

  def resources_known? = resources.values.all? { _1.is_a?(Integer) && _1.positive? }

  private

  def size_is_known
    return errors.add(:size, "is required") if size.blank?
    return errors.add(:size, "isn't in the catalog") unless custom? || instance_type

    return unless custom?

    RANGES.each do |field, range|
      next if field == :disk_gb && disk_gb.nil? && !disk_required?

      check_range(field, range)
    end
  end

  def check_range(field, range)
    value = public_send(field)
    typed = @attributes[field.to_s].value_before_type_cast # "1.5" casts to 1: what was typed decides
    whole = typed.is_a?(Integer) || typed.to_s.strip.match?(/\A\d{1,9}\z/)
    errors.add(field, "must be a whole number from #{range.first} to #{range.last.to_fs(:delimited)}") unless whole && value.is_a?(Integer) && range.cover?(value)
  end

  # Forgets what the first check remembered (RequestLock).
  def reset_checks
    @capacity = @capacity_result = nil
  end

  # A custom size names its own disk when it is new; a resize keeps the one it has.
  def disk_required? = custom?

  def warn_or_refuse(result)
    case result&.status
    when :unset, :refused then errors.add(:base, result.messages.join(" "))
    when :warn then errors.add(:accept_warning, "is needed: #{result.messages.drop(1).join(' ')}") unless accept_warning
    end
  end

  def under_request_lock(&) = RequestLock.hold(self, &)
end

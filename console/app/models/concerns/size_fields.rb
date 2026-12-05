# The size fields Request a VM and Resize share (P2-REQUEST, P2-RESIZE-RETIRE): a size from the catalog or "custom", with
# vCPU and memory typed for a custom size and a disk typed for either. The including class declares the attributes
# size, vcpus, memory_gb and disk_gb, and says what an empty disk means (default_disk_gb).
module SizeFields
  extend ActiveSupport::Concern

  CUSTOM = "custom".freeze
  RANGES = { vcpus: 1..256, memory_gb: 1..4096, disk_gb: 1..65_536 }.freeze

  def instance_type = size.to_s.match?(/\A\d{1,18}\z/) ? InstanceType.find_by(id: size) : nil

  def custom? = size == CUSTOM

  # The size asked for: the catalog size's, or what was typed; a disk typed replaces the default.
  def resources
    type = instance_type
    { vcpus: custom? ? vcpus : type&.vcpus, memory_gb: custom? ? memory_gb : type&.memory_gb, disk_gb: disk_gb.presence || default_disk_gb(type) }
  end

  def resources_known? = resources.values.all? { _1.is_a?(Integer) && _1.positive? }

  private

  def size_is_known
    return errors.add(:size, "is required") if size.blank?
    return errors.add(:size, "isn't in the catalog") unless custom? || instance_type

    RANGES.each do |field, range|
      next if field != :disk_gb && !custom?
      next if field == :disk_gb && disk_gb.nil? && !disk_required?

      value = public_send(field)
      typed = @attributes[field.to_s].value_before_type_cast # "1.5" casts to 1: what was typed decides
      whole = typed.is_a?(Integer) || typed.to_s.strip.match?(/\A\d{1,9}\z/)
      errors.add(field, "must be a whole number from #{range.first} to #{range.last.to_fs(:delimited)}") unless whole && value.is_a?(Integer) && range.cover?(value)
    end
  end

  # A custom size names its own disk when it is new; a resize keeps the one it has.
  def disk_required? = custom?

  def warn_or_refuse(result)
    case result&.status
    when :unset, :refused then errors.add(:base, result.messages.join(" "))
    when :warn then errors.add(:accept_warning, "is needed: #{result.messages.drop(1).join(' ')}") unless accept_warning
    end
  end

  # One change at a time for requests and resizes, checked again under the lock: two at once can't take one name or the
  # last of the capacity (review R89-6). Yields inside the transaction; returns what the block returns, or nil.
  def under_request_lock
    ChangeRequest.transaction do
      ChangeRequest.connection.execute(ChangeRequest.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "vm_request.submit" ]))
      @capacity = @capacity_result = nil
      raise ActiveRecord::Rollback unless valid?

      yield
    end || nil
  end
end

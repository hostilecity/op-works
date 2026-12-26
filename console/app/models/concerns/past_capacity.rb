# What a request does with the host's capacity check (P2-SIZES): refused past a total, and asked about past 80% of one, until
# accept_warning, which the including class declares, says to go ahead. Its message is a sentence of its own, shown without
# the field's name.
module PastCapacity
  extend ActiveSupport::Concern

  private

  def warn_or_refuse(result)
    case result&.status
    when :unset, :refused then errors.add(:base, result.messages.join(" "))
    when :warn then errors.add(:accept_warning, result.messages.drop(1).join(" ")) unless accept_warning
    end
  end

  # A volume's gigabytes: it has no vCPU and no memory. releasing: what it has already.
  def disk_result(disk_gb, releasing: 0) = Capacity.new.check(vcpus: 0, memory_gb: 0, disk_gb:, releasing: { disk_gb: releasing })
end

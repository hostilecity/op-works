# A port a VM exposes (ACCESS-PORTS, FR-6.2; owner, 2026-12-16, option A): a name, its ports and protocol, in the
# console's database only (ADR 0001's exception, recovered from the database's backup). Exposing changes no firewall
# rule: only a tenant's rules pick ports to reach (TenantAccessRequest), and each copies its ports into the tenant's
# generated access file. ExposeRequest saves and removes them, audited.
class PortExposure < ApplicationRecord
  belongs_to :instance

  validates :name, format: { with: Generated::AccessFile::EXPOSURE, message: "must be lowercase letters, digits and -, starting with a letter, 31 at most" },
                   uniqueness: { scope: :instance_id, message: "is exposed already on this instance" }
  validates :protocol, inclusion: { in: Generated::AccessFile::PROTOCOLS }
  validate :ports_valid

  # As the generated file takes it.
  def spec = { "ports" => ports, "protocol" => protocol }

  # 443/tcp, or 8000-8010/udp.
  def label = "#{ports.map { _1.tr(':', '-') }.join(', ')}/#{protocol.downcase}"

  def audit_label = "#{name} on #{instance.name}"

  # The ports given as words: 443, "8000-8010" or "80, 443", each a port or a range (8000:8010 in the file).
  def self.parse_ports(text) = text.to_s.split(/[\s,]+/).reject(&:empty?).map { _1.tr("-", ":") }

  def self.port?(value)
    return false unless value.is_a?(String) && Generated::AccessFile::PORT.match?(value)

    value.split(":").map(&:to_i).then { |nums| nums.all? { (1..65_535).cover?(_1) } && (nums.size == 1 || nums[0] < nums[1]) }
  end

  private

  def ports_valid
    return if ports.present? && ports.size <= 16 && ports.all? { self.class.port?(_1) }

    errors.add(:ports, "must be ports or ranges, such as 5432 or 8000-8010")
  end
end

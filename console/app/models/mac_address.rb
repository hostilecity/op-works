# A static MAC address the console assigned (VOLUME-REBUILD; owner, 2026-12-21): to a new instance at its request
# (VmRequest), or to an existing one, whose MAC ESXi generated, at its first rebuild (RebuildRequest). Its instance file
# sets it (Generated::InstanceFile's mac_address), and every rebuild keeps it.
#
# ESXi takes a static address only in 00:50:56:00:00:00 to 00:50:56:3f:ff:ff, the last 22 bits being number. Each
# is given out once, across every root and tenant, for current and retired instances alike: rows are never deleted,
# and an address any instance's state or file holds is skipped.
class MacAddress < ApplicationRecord
  PREFIX = "00:50:56".freeze
  LAST = 0x3F_FFFF

  Exhausted = Class.new(StandardError)

  validates :address, format: { with: Generated::InstanceFile::MAC_ADDRESS }

  # The address with the last 22 bits number.
  def self.address_for(number) = [ PREFIX, *[ number >> 16, (number >> 8) & 0xFF, number & 0xFF ].map { format("%02x", _1) } ].join(":")

  # A new address for the instance called name in tenant, recorded so it is never given out again. Run under the caller's
  # request lock; the table lock keeps two allocations apart whatever else holds.
  def self.allocate!(tenant:, name:)
    transaction do
      connection.execute("LOCK TABLE #{quoted_table_name} IN EXCLUSIVE MODE")
      held = in_use
      number = (maximum(:number) || 0) + 1
      number += 1 while held.include?(address_for(number))
      raise Exhausted, "every static MAC address from #{address_for(0)} to #{address_for(LAST)} is given out" if number > LAST

      create!(number:, address: address_for(number), tenant:, instance_name: name).address
    end
  end

  # Every MAC address an instance's state or main's file holds, current or retired.
  def self.in_use = Instance.pluck(:mac_address, Arel.sql("file_values->>'mac_address'")).flatten.compact.to_set
end

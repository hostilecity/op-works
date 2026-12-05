# The host's totals (P2-SIZES, FR-2.1; mockup sizes.html), entered once by an operator: the vCPU they allow to be
# reserved (more than the host's threads overcommits), memory and datastore disk. One row; until it exists, the
# capacity check refuses every request. Changing it needs a second factor and is audited.
class HostCapacity < ApplicationRecord
  RESOURCES = %i[vcpus memory_gb disk_gb].freeze

  validates :vcpus, numericality: { only_integer: true, in: 1..4096, message: "must be a whole number from 1 to 4,096" }
  validates :memory_gb, numericality: { only_integer: true, in: 1..65_536, message: "must be a whole number from 1 to 65,536" }
  validates :disk_gb, numericality: { only_integer: true, in: 1..1_048_576, message: "must be a whole number from 1 to 1,048,576" }

  def self.current = find_by(singleton: true)

  # Sets the totals. Returns false when nothing changed (and records nothing). Two first saves at once both find no row:
  # the singleton index refuses the second, which then retries once and finds the first's row (review R86-3).
  def self.set!(attributes, actor:, retried: false)
    transaction(requires_new: true) do
      capacity = lock.find_by(singleton: true) || new
      capacity.assign_attributes(attributes.slice(*RESOURCES))
      capacity.validate! # before "nothing changed", so 2.9 for 2 is refused, not ignored (review R86-8)
      changes = capacity.changes.slice(*RESOURCES.map(&:to_s))
      next false if changes.empty? && capacity.persisted?

      capacity.set_by_label = actor.email
      capacity.save!
      Audit.record(actor:, action: Audit::Actions::HOST_CAPACITY_CHANGED, target: capacity, target_label: "Host capacity", changes:)
      true
    end
  rescue ActiveRecord::RecordNotUnique
    raise if retried

    set!(attributes, actor:, retried: true)
  end
end

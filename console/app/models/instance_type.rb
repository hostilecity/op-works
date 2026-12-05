# A size in the catalog (P2-SIZES, FR-2.1; mockup sizes.html): what Request a VM offers beside a custom size. A size is
# a starting point: an instance keeps its own vCPU, memory and disk, so changing or removing a size changes no instance.
# Every change is audited (Audit::Actions::INSTANCE_TYPE_*).
class InstanceType < ApplicationRecord
  normalizes :name, with: ->(name) { name.to_s.squish }

  validates :name, presence: true, length: { maximum: 40 }, uniqueness: { case_sensitive: false, message: "is already used" }
  validates :vcpus, numericality: { only_integer: true, in: 1..256, message: "must be a whole number from 1 to 256" }
  validates :memory_gb, numericality: { only_integer: true, in: 1..4096, message: "must be a whole number from 1 to 4,096" }
  validates :disk_gb, numericality: { only_integer: true, in: 1..65_536, message: "must be a whole number from 1 to 65,536" }

  scope :by_size, -> { order(:vcpus, :memory_gb, :disk_gb, :name) }

  AUDITED = %w[name vcpus memory_gb disk_gb].freeze

  def self.add!(attributes, actor:)
    type = new(attributes)
    type.saving_name_once do
      transaction do
        type.save!
        Audit.record(actor:, action: Audit::Actions::INSTANCE_TYPE_ADDED, target: type, changes: type.slice(*AUDITED).transform_values { [ nil, _1 ] })
        type
      end
    end
  end

  # Returns false when nothing changed (and records nothing).
  def change!(attributes, actor:)
    assign_attributes(attributes)
    validate! # before "nothing changed", so 2.9 for 2 is refused, not ignored (review R86-8)
    changes = self.changes.slice(*AUDITED)
    return false if changes.empty?

    saving_name_once do
      transaction do
        save!
        Audit.record(actor:, action: Audit::Actions::INSTANCE_TYPE_CHANGED, target: self, changes:)
        true
      end
    end
  end

  # Two saves of one name at once both pass the uniqueness check; the index refuses the second, which reads as the same
  # "is already used" beside the field (review R86-4).
  def saving_name_once
    yield
  rescue ActiveRecord::RecordNotUnique
    errors.add(:name, "is already used")
    raise ActiveRecord::RecordInvalid, self
  end

  def remove!(actor:)
    transaction do
      destroy!
      Audit.record(actor:, action: Audit::Actions::INSTANCE_TYPE_REMOVED, target: self, changes: slice(*AUDITED).transform_values { [ _1, nil ] })
    end
  end

  def audit_label = name

  def summary = "#{vcpus} vCPU, #{memory_gb} GB, #{disk_gb} GB"
end

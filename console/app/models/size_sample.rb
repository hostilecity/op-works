# One size, as a size_check run read it (P5-SIZES, FR-5.5): a database's pg_database_size, or a filesystem's usage with
# its size as the limit. Daily, per instance; the Backups card charts them and estimates when a filesystem fills.
class SizeSample < ApplicationRecord
  KINDS = %w[database filesystem].freeze
  WINDOW = 90.days
  # A filesystem expected to fill within this raises an alert (AC-5.4).
  ALERT_WITHIN = 30.days

  belongs_to :run, optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :project, :name, :subject, :taken_at, presence: true
  validates :bytes, numericality: { greater_than_or_equal_to: 0, only_integer: true }

  scope :for_instance, ->(project, name) { where(project:, name:) }

  # One subject's samples over the window, oldest first.
  Series = Data.define(:kind, :subject, :samples) do
    def latest = samples.last

    def first = samples.first

    def change = latest.bytes - first.bytes

    def days = ((latest.taken_at - first.taken_at) / 1.day)

    # Bytes a day at the window's rate, or nil with under a week of samples (too few to say).
    def rate = days >= 7 ? change / days : nil

    # When a filesystem fills at that rate: nil when it isn't growing, or there's too little to tell.
    def full_at
      return nil unless kind == "filesystem" && latest.capacity && rate&.positive?

      latest.taken_at + (((latest.capacity - latest.bytes) / rate) * 1.day)
    end
  end

  # Each subject's series for one instance over the window: databases first, then filesystems, by name.
  def self.series_for(project, name, now: Time.current)
    for_instance(project, name).where(taken_at: (now - WINDOW)..).order(:taken_at).group_by { [ _1.kind, _1.subject ] }
                               .sort_by { |(kind, subject), _| [ KINDS.index(kind), subject ] }
                               .map { |(kind, subject), rows| Series.new(kind:, subject:, samples: rows) }
  end

  # Filesystems on current instances expected to fill within ALERT_WITHIN: [[project, name, series]].
  def self.filling(now: Time.current)
    instances = Instance.current.pluck(:project, :name)
    instances.flat_map do |project, name|
      series_for(project, name, now:).select { _1.full_at && _1.full_at < now + ALERT_WITHIN }.map { [ project, name, _1 ] }
    end
  end
end

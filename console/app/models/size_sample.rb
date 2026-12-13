# One size, as a size_check run read it (P5-SIZES, FR-5.5): a database's pg_database_size, or a filesystem's usage with
# its size as the limit. Daily, per instance; the Backups card charts them and estimates when a filesystem fills.
class SizeSample < ApplicationRecord
  KINDS = %w[database filesystem].freeze
  WINDOW = 90.days
  # A filesystem expected to fill within this raises an alert (AC-5.4).
  ALERT_WITHIN = 30.days
  # Sizes older than this aren't news: a host whose checks fail stops raising alerts from them (review R157-4).
  STALE_AFTER = 3.days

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

  # Each subject's series for one instance over the window, databases first, then filesystems, by name: only the
  # subjects the latest check measured, so a dropped database or an unmounted filesystem leaves the card (R157-4).
  def self.series_for(project, name, now: Time.current) = series_from(for_instance(project, name).where(taken_at: (now - WINDOW)..).order(:taken_at, :id).to_a)

  # series_for of each instance among these, by [project, name], in one query (INSTANCES-TABLE); one without samples
  # is left out.
  def self.series_by_instance(projects:, names:, now: Time.current)
    where(project: projects, name: names, taken_at: (now - WINDOW)..).order(:taken_at, :id).to_a
      .group_by { [ _1.project, _1.name ] }.transform_values { series_from(_1) }
  end

  # What the Disk signal needs of each instance among these, by [project, name], in two queries however many samples
  # (TOPBAR-BELL): each filesystem the latest check measured, as a series of only its first sample in the window and its
  # latest, which give the same rate and full_at as the whole window. The bell reads this on every page, where 90 days of
  # samples would be too many.
  def self.disks_by_instance(projects:, names:, now: Time.current)
    window = where(project: projects, name: names, taken_at: (now - WINDOW)..)
    latest = window.select("DISTINCT ON (project, name, kind, subject) size_samples.*").order(:project, :name, :kind, :subject, taken_at: :desc, id: :desc).to_a
    first = window.where(kind: "filesystem").select("DISTINCT ON (project, name, subject) size_samples.*").order(:project, :name, :subject, :taken_at, :id)
                  .index_by { [ _1.project, _1.name, _1.subject ] }
    latest.group_by { [ _1.project, _1.name ] }.transform_values do |rows|
      measured = rows.map(&:taken_at).max
      rows.select { _1.kind == "filesystem" && _1.taken_at == measured }.sort_by(&:subject)
          .map { Series.new(kind: "filesystem", subject: _1.subject, samples: [ first.fetch([ _1.project, _1.name, _1.subject ]), _1 ].uniq) }
    end
  end

  # Rows of one instance, oldest first, as series: each kind and subject the latest reading still measured.
  def self.series_from(rows)
    latest = rows.last&.taken_at
    rows.group_by { [ _1.kind, _1.subject ] }
        .select { |_, samples| samples.last.taken_at == latest }
        .sort_by { |(kind, subject), _| [ KINDS.index(kind), subject ] }
        .map { |(kind, subject), samples| Series.new(kind:, subject:, samples:) }
  end

  # Filesystems on current instances, measured within STALE_AFTER, expected to fill within ALERT_WITHIN:
  # [[project, name, series]]. Only instances with a recent sample are read.
  def self.filling(now: Time.current)
    recent = where(kind: "filesystem", taken_at: (now - STALE_AFTER)..).distinct.pluck(:project, :name)
    (recent & Instance.current.pluck(:project, :name)).flat_map do |project, name|
      series_for(project, name, now:).select { _1.full_at && _1.full_at < now + ALERT_WITHIN }.map { [ project, name, _1 ] }
    end
  end

  # The window's samples are all that's shown or used: older ones go, daily (SizeChecksJob).
  def self.prune!(now: Time.current) = where(taken_at: ...(now - WINDOW - 1.day)).delete_all
end

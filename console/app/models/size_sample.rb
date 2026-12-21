# One size, as a size_check run read it (P5-SIZES, FR-5.5): a database's pg_database_size, or a filesystem's usage with
# its size as the limit. Daily, per instance; the Backups card charts them and estimates when a filesystem fills.
class SizeSample < ApplicationRecord
  KINDS = %w[database filesystem].freeze
  WINDOW = 90.days
  # A filesystem expected to fill within this raises an alert (AC-5.4).
  ALERT_WITHIN = 30.days
  # Sizes older than this aren't news: a host whose checks fail stops raising alerts from them (review R157-4).
  STALE_AFTER = 3.days
  # The filesystems of the disks that can be resized and monitored: the system disk's root, and each attached volume at
  # /srv/<name> (monitored; VOLUME-DISKS). The Disk signal, the disk chip and the disk-fill alert read only these; other
  # filesystems, such as /boot/efi, a separate /var or tmpfs, are kept in the CSV only (owner, 2026-12-19).
  MONITORED = %w[/].freeze
  # Later than any filesystem fills: one that isn't filling sorts after those that are.
  FAR = Time.utc(9999)

  belongs_to :run, optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :tenant, :name, :subject, :taken_at, presence: true
  validates :bytes, numericality: { greater_than_or_equal_to: 0, only_integer: true }

  scope :for_instance, ->(tenant, name) { where(tenant:, name:) }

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
  def self.series_for(tenant, name, now: Time.current) = series_from(for_instance(tenant, name).where(taken_at: (now - WINDOW)..).order(:taken_at, :id).to_a)

  # series_for of each instance among these, by [tenant, name], in one query (INSTANCES-TABLE); one without samples
  # is left out.
  def self.series_by_instance(tenants:, names:, now: Time.current)
    where(tenant: tenants, name: names, taken_at: (now - WINDOW)..).order(:taken_at, :id).to_a
      .group_by { [ _1.tenant, _1.name ] }.transform_values { series_from(_1) }
  end

  # What the Disk signal needs of each instance among these, by [tenant, name], in two queries however many samples
  # (TOPBAR-BELL): each filesystem the latest check measured, as a series of only its first sample in the window and its
  # latest, which give the same rate and full_at as the whole window. The bell reads this on every page, where 90 days of
  # samples would be too many.
  def self.disks_by_instance(tenants:, names:, now: Time.current)
    window = where(tenant: tenants, name: names, taken_at: (now - WINDOW)..)
    latest = window.select("DISTINCT ON (tenant, name, kind, subject) size_samples.*").order(:tenant, :name, :kind, :subject, taken_at: :desc, id: :desc).to_a
    first = window.where(kind: "filesystem").select("DISTINCT ON (tenant, name, subject) size_samples.*").order(:tenant, :name, :subject, :taken_at, :id)
                  .index_by { [ _1.tenant, _1.name, _1.subject ] }
    latest.group_by { [ _1.tenant, _1.name ] }.transform_values do |rows|
      measured = rows.map(&:taken_at).max
      rows.select { _1.kind == "filesystem" && _1.taken_at == measured }.sort_by(&:subject)
          .map { Series.new(kind: "filesystem", subject: _1.subject, samples: [ first.fetch([ _1.tenant, _1.name, _1.subject ]), _1 ].uniq) }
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

  # The filesystems monitored on an instance with these volume mounts: / and each of them.
  def self.monitored(volume_mounts) = [ *MONITORED, *volume_mounts ]

  # Monitored filesystems on current instances, measured within STALE_AFTER, expected to fill within ALERT_WITHIN:
  # [[tenant, name, series]]. Only instances with a recent sample are read.
  def self.filling(now: Time.current)
    recent = where(kind: "filesystem", taken_at: (now - STALE_AFTER)..).distinct.pluck(:tenant, :name)
    current = recent & Instance.current.pluck(:tenant, :name)
    mounts = Volume.mounts_by_instance(tenants: current.map(&:first).uniq, names: current.map(&:last).uniq)
    current.flat_map do |tenant, name|
      watched = monitored(mounts.fetch([ tenant, name ], []))
      series_for(tenant, name, now:).select { _1.subject.in?(watched) && _1.full_at && _1.full_at < now + ALERT_WITHIN }.map { [ tenant, name, _1 ] }
    end
  end

  # Samples as CSV (P5-SIZES, VOLUME-DISKS): one line each, with the instance's tenant and name first when asked. A cell a
  # spreadsheet would read as a formula is prefixed with ' (review R157-5); one with a quote, comma or line break is
  # quoted.
  def self.csv(rows, instance: false)
    cell = lambda do |value|
      text = value.to_s
      text = "'#{text}" if text.match?(/\A[=+\-@\t\r]/)
      text.match?(/[",\r\n]/) ? "\"#{text.gsub('"', '""')}\"" : text
    end
    head = %w[taken_at kind subject bytes capacity]
    lines = rows.map { [ _1.taken_at.utc.iso8601, _1.kind, _1.subject, _1.bytes, _1.capacity ] }
    lines = lines.zip(rows).map { |line, row| [ row.tenant, row.name, *line ] } if instance
    [ instance ? [ "tenant", "instance", *head ] : head, *lines ].map { |line| line.map(&cell).join(",") }.join("\n") + "\n"
  end

  # The window's samples are all that's shown or used: older ones go, daily (SizeChecksJob).
  def self.prune!(now: Time.current) = where(taken_at: ...(now - WINDOW - 1.day)).delete_all
end

# An image the worker built (P3-BUILD, FR-3.1, ADR 0005): one row per build, with what it recorded. That covers the
# Debian release and the ISO's SHA-256 (as Packer verified it), the commit of images/ it was built from, the OVA and
# its SHA-256, the package list, and the fleet agent release VMs from it install, and what each gate of its test boot
# found (P3-GATES). Written by Runs::ImageBuildJob. Only an image that passed every gate is built. Promotion arrives
# with P3-PROMOTE.
class Image < ApplicationRecord
  STATES = %w[building built failed].freeze
  VERSION = /\A[a-z0-9][a-z0-9.-]{1,63}\z/
  # Builds weekly; one missed (none built for longer than this) raises an alert (Alerts::CheckJob).
  OVERDUE_AFTER = 8.days

  belongs_to :build_run, class_name: "Run"

  # Images reloads in place as a build starts, records and ends.
  after_commit { Turbo::StreamsChannel.broadcast_refresh_later_to(:images) }

  validates :version, format: { with: VERSION }, uniqueness: true
  validates :state, inclusion: { in: STATES }

  scope :newest_first, -> { order(created_at: :desc, id: :desc) }
  scope :built, -> { where(state: "built") }

  STATES.each { |state| define_method(:"#{state}?") { self.state == state } }

  # This week's name, debian13-2026-w48, with -2, -3… for more builds in one week (Build now). The weeks are ISO weeks
  # that start on Sunday, as the build does: Sunday's build names the week it starts, so the scheduled build is the
  # week's first and a weekday Build now is the one that takes a suffix (review R93-11).
  def self.next_version(now = Time.current)
    base = "debian13-#{(now.utc + 1.day).strftime('%G-w%V')}"
    taken = where(version: base).or(where("version LIKE ?", "#{sanitize_sql_like(base)}-%")).pluck(:version).to_set
    taken.include?(base) ? "#{base}-#{(2..).find { !taken.include?("#{base}-#{_1}") }}" : base
  end

  # Starts a build unless one is queued or running (the weekly schedule and Build now). Returns the run, or nil.
  # One caller at a time, so the schedule and a click can't both start one.
  def self.build!(actor:)
    Run.transaction do
      Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "images.build" ]))
      next nil if Run.where(job_type: "image_build", state: %w[queued running]).exists?

      Runs.start!(job_type: "image_build", parameters: { image: "debian13" }, actor:)
    end
  end

  # When the last image was built, or nil.
  def self.last_built_at = built.maximum(:built_at)

  def package_list = packages.to_s.lines(chomp: true)

  # Whether the CIS-aligned role ran in this build (P3-HARDEN), as its package list shows: the role installs auditd and
  # nftables, and the list is taken after it. Builds from before the role have neither (review R94-5).
  def hardened? = built? && %w[auditd nftables].all? { |name| package_list.any? { _1.start_with?("#{name} ") } }

  # The gate that failed, by its name on the page, or nil.
  def failed_gate_label = failed_gate && Runs::ImageBuildJob::GATES[failed_gate]

  def audit_label = version
end

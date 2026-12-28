# An image the worker built (P3-BUILD, FR-3.1, ADR 0005): one row per build, with what it recorded. Each belongs to a
# family (ADR 0020, config/image_families.yml), with its own versions, default and retention. That covers the OS
# release and the ISO's SHA-256 (as Packer verified it), the commit of images/ it was built from, the OVA and
# its SHA-256, the package list, and the fleet agent release VMs from it install, and what each gate of its test boot
# found (P3-GATES). Written by Runs::ImageBuildJob. Only an image that passed every gate is built: a candidate, until
# an operator promotes it to the default that new requests use (P3-PROMOTE, FR-3.3). Builds no instance uses and older
# than the retention are retired: their OVA is deleted (Runs::ImageBuildJob, after each build).
class Image < ApplicationRecord
  STATES = %w[building built failed].freeze
  VERSION = /\A[a-z0-9][a-z0-9.-]{1,63}\z/
  # Builds weekly; one missed (none built for longer than this) raises an alert (Alerts::CheckJob).
  OVERDUE_AFTER = 8.days
  # Requests and resizes whose files an apply may still create from, for this long after it (FR-3.3): until the next
  # plan records the VM's image on its instance, an image they name is in use.
  APPLIED_GRACE = 1.day

  belongs_to :build_run, class_name: "Run"

  # Kept for the release before families, until a later migration drops it (os_version replaces it).
  self.ignored_columns += %w[debian_version]

  # Images reloads in place as a build starts, records and ends.
  after_commit { Turbo::StreamsChannel.broadcast_refresh_later_to(:images) }

  validates :version, format: { with: VERSION }, uniqueness: true
  validates :family, inclusion: { in: ->(_) { ImageFamilies.keys } }
  validates :state, inclusion: { in: STATES }

  scope :newest_first, -> { order(created_at: :desc, id: :desc) }
  scope :built, -> { where(state: "built") }
  scope :failed, -> { where(state: "failed") }
  scope :current, -> { where(retired_at: nil) }
  scope :of_family, ->(family) { where(family: family.to_s) }

  STATES.each { |state| define_method(:"#{state}?") { self.state == state } }

  # This week's name in a family, debian13-2026-w48, with -2, -3… for more builds in one week (Build now). The weeks are ISO weeks
  # that start on Sunday, as the build does: Sunday's build names the week it starts, so the scheduled build is the
  # week's first and a weekday Build now is the one that takes a suffix (review R93-11). on_disk: the folders the worker
  # has, whose names are taken too. A restored database may not know the newest builds (OPS-CONSOLE-RECOVERY), and a
  # build that took one's name would fail and delete it.
  def self.next_version(family, now = Time.current, on_disk: [])
    base = "#{ImageFamilies.fetch(family).key}-#{(now.utc + 1.day).strftime('%G-w%V')}"
    taken = where(version: base).or(where("version LIKE ?", "#{sanitize_sql_like(base)}-%")).pluck(:version).to_set.merge(on_disk)
    taken.include?(base) ? "#{base}-#{(2..).find { !taken.include?("#{base}-#{_1}") }}" : base
  end

  # Why it failed: in plain words where its build said only how a tool ended (FAILURE-WHY), else what the build said.
  def failed_because
    why = (build_run&.why if Runs::Why.wordless?(failure)) or return failure
    [ why.sentence, why.rest(failure) ].compact.join(" ")
  end

  # A family's last build that reached its test boot (R108-8), or nil.
  def self.gated(family) = of_family(family).newest_first.where.not(state: "building").where.not(gates: {}).first

  # Queues a family's build unless that family's is already queued or running (the weekly schedule and Build now).
  # Returns the run, or nil. Another family's build may be queued meanwhile: Runs::ImageBuildJob runs one at a time.
  # One caller at a time, so the schedule and a click can't both queue one; the lock guards only the queueing.
  def self.build!(family:, actor:)
    family = ImageFamilies.fetch(family)
    Run.transaction do
      Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "images.build" ]))
      next nil if Run.where(job_type: "image_build", state: %w[queued running]).where("parameters ->> 'image' = ?", family.key).exists?

      Runs.start!(job_type: "image_build", parameters: { image: family.key }, actor:)
    end
  end

  # Why a build of a family that is off can't start now, or nil: it gives way to the weekly families' builds, and what the
  # worker signs in with must be set up.
  def self.unready(family)
    ahead = Run.where(job_type: "image_build", state: %w[queued running]).order(:id).filter_map { ImageFamilies[_1.parameters["image"]] }.find(&:enabled?)
    return "#{ahead.label} is building. Build #{family.label} when it's done." if ahead

    missing = Runs::ImageBuildJob::NEEDED.map { Integration.for(_1) }.reject(&:set_up?).map(&:label)
    "Set up #{missing.to_sentence} in Settings first." if missing.any?
  end

  # A family's last build when it failed before it made an image, so nothing else on Images shows it, or nil.
  def self.unstarted_build(family)
    last = Run.where(job_type: "image_build").where("parameters ->> 'image' = ?", family.to_s).order(:id).last
    last if last&.state == "failed" && !exists?(build_run_id: last.id)
  end

  # When the weekly builds start next: Sundays at 03:00 UTC (config/recurring.yml's build_image).
  def self.next_build_at(now = Time.current)
    start = now.utc.beginning_of_week(:sunday) + 3.hours
    start > now ? start : start + 1.week
  end

  # When the last image was built, in a family or any, or nil.
  def self.last_built_at(family = nil) = (family ? built.of_family(family) : built).maximum(:built_at)

  # The image Request a VM creates a family's VMs from: its last promoted (FR-3.3), or nil before any is.
  def self.default(family) = built.current.of_family(family).where.not(promoted_at: nil).order(promoted_at: :desc, id: :desc).first

  # The same for what may be made from it: nil while the family is off.
  def self.offered(family) = (default(family) if ImageFamilies[family]&.enabled?)

  # The family of the image at a path: its build's, or for console.yml's default_image, Debian 13's; else nil.
  def self.family_of(path)
    return if path.blank?

    where(ova_path: path).pick(:family) || (ImageFamilies::DEFAULT_IMAGE if path == Rails.configuration.x.console[:default_image].to_h.symbolize_keys[:ovf_path])
  end

  # How long an unused build is kept (console.yml image_retention_weeks, default 8).
  def self.retention = Rails.configuration.x.console.fetch(:image_retention_weeks, 8).to_i.weeks

  # OVA paths something still needs. The vSphere provider checks the file of every VM in a root on each plan, so this
  # reads every place one can be named (R114-1): the generated instance files on main (the last merged change for each
  # file, unless it removed it), the changes not settled yet, whatever their age, and those applied or failed lately; each
  # instance's OVA as state or the plan records it; and console.yml's default_image.
  def self.paths_in_use
    on_main = ChangeRequest.merged_newest_first.reorder(:target_path, merged_at: :desc, id: :desc).select("DISTINCT ON (target_path) kind, files")
                           .reject { _1.kind == "retire" }
    unsettled = ChangeRequest.pending.or(ChangeRequest.where(state: %w[applied failed], updated_at: APPLIED_GRACE.ago..)).select(:files)
    named = (on_main + unsettled).flat_map { Array(_1.files) }.filter_map { _1.is_a?(Hash) ? _1.dig("write", "image_ovf") : nil }
    instances = Instance.current.where.not(ovf_path: nil).distinct.pluck(:ovf_path)
    (named + instances + [ Rails.configuration.x.console[:default_image].to_h.symbolize_keys[:ovf_path] ]).compact.to_set
  end

  # Built, current images to retire now: not their family's default, not its newest built, no longer in use, and older
  # than the retention. family: only that one's.
  def self.retirable(family: nil, now: Time.current)
    built = family ? self.built.of_family(family) : self.built
    keep = built.current.distinct.pluck(:family).flat_map { [ default(_1)&.id, built.current.of_family(_1).order(built_at: :desc, id: :desc).first&.id ] }.compact
    in_use = paths_in_use
    built.current.where.not(id: keep).where(built_at: ..(now - retention)).reject { in_use.include?(_1.ova_path) }
  end

  # Promotion, retirement and proposing a change that names an image take this lock, so retirement never deletes an
  # image another of them chose meanwhile (R114-6). Inside a transaction.
  def self.lock_use! = connection.execute(sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "images.use" ]))

  # Marks it retired when it is still retirable, under the lock, audited as the system; the caller then deletes its OVA.
  # Returns false when it is in use, the default or the newest again.
  def retire!(now: Time.current)
    self.class.transaction do
      self.class.lock_use!
      lock!
      next false unless VERSION.match?(version) && self.class.retirable(family:, now:).include?(self)

      update!(retired_at: now)
      Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::IMAGE_RETIRED, target: self, changes: { "ova_path" => [ ova_path, nil ] })
      true
    end
  end

  # How many current instances were created from this image.
  def instance_count = Instance.current.where(ovf_path: ova_path).count

  def default? = self.class.default(family)&.id == id

  def family_label = ImageFamilies[family]&.label || family

  def retired? = retired_at.present?

  # Built, not retired, not the default, of a family that is on, with every check its family has: what an operator may promote.
  def candidate? = built? && !retired? && promoted_at.nil? && offered? && !unchecked?

  # Built before its family had the baseline gate, so nobody knows whether it would pass (UBI-GATES): it is built again
  # instead of promoted. One in use already stays in use.
  def unchecked? = built? && promoted_at.nil? && !gates.key?("baseline") && (ImageFamilies[family]&.baseline_gate? || false)

  # Whether its family is on, so that instances may be made from it.
  def offered? = ImageFamilies[family]&.enabled? || false

  # Makes this image the default for new requests (FR-3.3), audited. The caller checked a second factor: promoting
  # is an approval (FR-S.2). Returns false when it isn't a candidate any more.
  def promote!(actor:)
    self.class.transaction do
      self.class.lock_use!
      lock!
      next false unless candidate?

      before = self.class.default(family)&.version
      update!(promoted_at: Time.current, promoted_by_label: actor.email)
      Audit.record(actor:, action: Audit::Actions::IMAGE_PROMOTED, target: self, changes: { "default" => [ before, version ] })
      true
    end
  end

  def package_list = packages.to_s.lines(chomp: true)

  # Whether the CIS-aligned role ran in this build (P3-HARDEN), as its package list shows: the role installs auditd and
  # nftables, and the list is taken after it. Builds from before the role have neither (review R94-5).
  def hardened? = built? && %w[auditd nftables].all? { |name| package_list.any? { _1.start_with?("#{name} ") } }

  # The gates it is held to, by their names on the page. The baseline gate is only for a family that has it on, and stays on
  # the page of an image it was recorded on. An unchecked image's page has it too, to say that it is missing.
  def gate_labels
    held = gates.key?("baseline") || unchecked? || (gates.empty? && ImageFamilies[family]&.baseline_gate?)
    held ? Runs::ImageBuildJob::GATES : Runs::ImageBuildJob::GATES.except("baseline")
  end

  # The gate that failed, by its name on the page, or nil.
  def failed_gate_label = failed_gate && Runs::ImageBuildJob::GATES[failed_gate]

  def audit_label = version
end

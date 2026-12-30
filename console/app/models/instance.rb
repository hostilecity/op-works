# A VM in a tenant's Terraform root (P1-IMPORT, FR-1.2), as the root's latest plan saw it: declared in git, held in
# state, and observed in vSphere. Written by Runs::PlanJob; protected is set by hand (bin/rails instances:protect).
class Instance < ApplicationRecord
  belongs_to :last_plan_run, class_name: "Run", optional: true
  # The ports it exposes (ACCESS-PORTS): the console's database only, ADR 0001's exception.
  has_many :port_exposures, -> { order(:name) }, dependent: :delete_all

  # tenant: the key of the tenant whose root holds its file (legacy/fleet, or fleet for a new tenant).
  validates :tenant, inclusion: { in: ->(_) { Tenants::Roots.tenants } }
  validates :name, presence: true, uniqueness: { scope: :tenant }

  # When it was first seen to exist, whoever recorded it: never unset (FIRST-RUN).
  before_save { self.first_in_state_at ||= Time.current if in_state? }

  scope :current, -> { where(removed_at: nil) }
  # Off because someone stopped it from the console (INSTANCE-POWER): nothing about that needs the owner. stopped_at is when
  # it was asked to, so one still going down isn't yet; it is cleared once the instance is seen running, whoever started it.
  scope :stopped_here, -> { where(power_state: "off").where.not(stopped_at: nil) }
  NOT_STOPPED = { stopped_at: nil, stopped_by_label: nil }.freeze
  # Differs between git, state and vSphere (P1-DRIFT): settings that differ, or one of the three missing it.
  scope :drifted, -> { current.where("jsonb_array_length(drift) > 0 OR NOT in_git OR NOT in_state") }
  scope :in_tenant, ->(tenant) { tenant ? where(tenant:) : all }

  # Its tenant in words: the name, with (Legacy) for a legacy tenant.
  def tenant_label = Tenants::Roots.label(tenant)

  def audit_label = "#{name} in #{tenant_label}"

  def size
    return nil unless num_cpus && memory_mb

    "#{num_cpus} vCPU, #{memory_gb} GB#{", #{disk_gb} GB" if disk_gb}"
  end

  # Memory in GB to one place, whole when it rounds so (4, not 4.0; 1000 MB reads 1); nil when not known.
  def memory_gb
    return unless memory_mb

    rounded = (memory_mb / 1024.0).round(1)
    rounded == rounded.to_i ? rounded.to_i : rounded
  end

  def running? = power_state == "on"

  # Whether the key with this fingerprint is known to sign in to it (SSH-KEYS).
  def opened_by?(fingerprint) = Array(ssh_keys).any? { _1["fingerprint"] == fingerprint }

  # The fingerprint of its deploy key, if that was approved: it belongs there, whatever was taken off every instance.
  def approved_key = (deploy_key["fingerprint"] if deploy_key && !deploy_key["stranger"])

  # Whether its deploy key was approved and isn't known to be on it, or one that was taken off is, or may be, still there (InstanceKey).
  def deploy_key_owed?
    return old_key_works? || (old_deploy_keys.any? && ssh_keys.nil?) if deploy_key.nil?

    !deploy_key["stranger"] && (!opened_by?(deploy_key["fingerprint"]) || old_key_works?)
  end

  # Whether it is known to have a deploy key that main says was taken off. One that is the console's own or on every instance belongs there.
  def old_key_works?
    there = (old_deploy_keys - [ deploy_key&.fetch("fingerprint") ]).select { opened_by?(_1) }
    there.any? && (there - [ Integrations::InstanceAccess.current, *SshKey.given.pluck(:fingerprint) ]).any?
  end

  # The open change that gives it one, or another, or takes it off, or nil.
  def deploy_key_change = ChangeRequest.pending.find_by(kind: "deploy_key", target_path: [ Generated::InstanceKeyFile, Generated::OldKeysFile ].map { _1.path_for(tenant, name) })

  # Why nobody knows which keys open it now, or nil: it was never read, the last read failed, or that was long ago. What was read
  # before stays, with when.
  SSH_KEYS_CURRENT = 2.days
  def ssh_keys_unknown
    return ssh_keys_unread if ssh_keys_unread
    return "Not read yet" unless ssh_keys

    (power_state == "off" ? "It's off" : "Not read lately") if ssh_keys_read_at&.before?(SSH_KEYS_CURRENT.ago)
  end

  # Whether the last try to read its keys, or to change them, was refused at the door (Runs::Reach).
  def refuses_console? = [ ssh_keys_note, ssh_keys_unread ].compact.any? { Runs::Reach.said("#{_1}.") == :sign_in }

  def stopped_here? = power_state == "off" && stopped_at.present?

  # Those a scheduled check can reach: [tenant, name] of every current instance that wasn't stopped from the console.
  def self.checkable = current.pluck(:tenant, :name).to_set - stopped_here.pluck(:tenant, :name)

  # Records what a check of an instance found, unless it was stopped from the console: then it only failed for that, and
  # what was found before it stopped stands.
  def self.record_check(model, tenant:, name:, **) = (model.create!(tenant:, name:, **) unless stopped_here.exists?(tenant:, name:))

  # The console build it was created from (FR-3.3), by its OVA, or nil.
  def image = ovf_path && Image.find_by(ova_path: ovf_path)

  def drifted? = drift.any? || !in_git || !in_state

  # The family its image is of, else the one its guest ID names: never the one said by hand.
  def image_family(image = self.image) = image&.family || ImageFamilies.by_guest_id[guest_id]

  # Whether it runs its family's current image ({ ovf_path:, built_at: }, as VmRequest.image has it) or one built after it, or
  # nil when either isn't known. An older build can be promoted after a newer one.
  def image_current?(current, image: self.image)
    return if ovf_path.blank? || current.nil?

    ovf_path == current[:ovf_path] || (image&.built_at && current[:built_at] ? image.built_at > current[:built_at] : false)
  end

  def drift_of(kind) = drift.select { _1["kind"] == kind }

  # Where git declares it, by the convention instance files follow (ADR 0004); nil for a for_each or count instance.
  def instance_file = (in_git && address == "module.#{name}") ? Generated::Writer.path_for(tenant, name) : nil

  # Marks or clears protection, audited. A protected instance is never offered for retiring or shrinking, and a plan
  # that destroys it is refused (FR-1.2, enforced when plans are reviewed, P2-APPROVE-APPLY).
  def protect!(value, actor:)
    transaction do
      next false if protected == value

      update!(protected: value)
      Audit.record(actor:, action: value ? Audit::Actions::INSTANCE_PROTECTED : Audit::Actions::INSTANCE_UNPROTECTED, target: self,
                   changes: { "protected" => [ !value, value ] })
      true
    end
  end

  # Whether a person may say what it runs (UBI-REQUEST): where the console doesn't know, or to correct what was said by
  # hand (owner, 2026-12-27). Never where its image tells.
  def system_choosable? = ImageFamilies[family].nil? || (family_by_hand && Image.family_of(ovf_path).nil?)

  # Says it, audited. False, with nothing changed, where it may not be said or isn't a family, or while a rebuild holds the
  # instance, whose image was picked by what it ran then. Under the request lock, so none opens at the same moment.
  def choose_system!(family, actor:)
    transaction do
      RequestLock.take
      lock!
      next false unless system_choosable? && ImageFamilies[family] && RebuildRequest.rebuild_refusal(self).nil?
      next true if self.family == family

      before = ImageFamilies[self.family]&.label
      update!(family:, family_by_hand: true)
      Audit.record(actor:, action: Audit::Actions::INSTANCE_SYSTEM_CHOSEN, target: self, changes: { "system" => [ before, ImageFamilies.fetch(family).label ] })
      true
    end
  end

  # The records keyed by tenant that follow a VM moved into another tenant (ADR 0023 point 5, step 5): besides its row.
  MOVED_RECORDS = [ "InstanceService", "BackupCheck", "ServiceCheck", "SizeSample", "PostgresRead" ].freeze

  # The records keyed by its name, all of which a rename changes; and those with one row for each name, where one under the
  # new name can only be from a plan of main made meanwhile.
  NAMED_RECORDS = [ *MOVED_RECORDS, "RunnerRead", "TunnelRead", "DockerRead" ].freeze
  ONE_EACH = %w[InstanceService PostgresRead RunnerRead TunnelRead DockerRead].freeze

  # Gives an instance its new name and DNS name (INSTANCE-RENAME), inside the caller's transaction, once vSphere and DNS have
  # them: the same row, so its page, its exposed ports and its Fleet Security host stay, and everything kept under its name.
  # What happened before is history: changes, runs and audit entries keep the name they had.
  def self.rename_records!(change)
    # One at a time, so that a rename is never seen after a later one: what has taken in the later one is past it
    # (Maintenance.renamed).
    connection.execute("SELECT pg_advisory_xact_lock(hashtext('instance.rename_records'))")
    tenant, from, to = change.root, change.renamed_from, change.instance_name
    instance = current.find_by!(tenant:, name: from)
    values = change.files.first.fetch("write")
    if change.name_changes?
      ONE_EACH.each { _1.constantize.where(tenant:, name: to).delete_all }
      NAMED_RECORDS.each { _1.constantize.where(tenant:, name: from).update_all(name: to) }
      Volume.where(tenant:, instance_name: from).update_all(instance_name: to)
      Volume.where(tenant:, attached_to: from).update_all(attached_to: to)
      MacAddress.where(address: values["mac_address"]).update_all(instance_name: to)
      Alerts.rename!(from, to)
    end
    # Its services file, and those of the tunnels that route to it, as the merge left them.
    change.files.filter_map { _1["services"] }.each { |file| InstanceService.where(tenant: file["tenant"] || tenant, name: file["name"]).update_all(services: YAML.safe_load(file["content"]) || {}) }
    ChangeRequest.where(kind: "rename", state: "applied").where("rename_facts @> ?", { left: { tunnels: [ [ tenant, from ] ] } }.to_json).find_each do |other|
      other.update!(rename_facts: other.rename_facts.deep_merge("left" => { "tunnels" => other.left_tunnels.map { _1 == [ tenant, from ] ? [ tenant, to ] : _1 } }))
    end
    # What its earlier renames had left is this one's now.
    earlier = ChangeRequest.where(kind: "rename", root: tenant, state: "applied").where("rename_facts->'left' <> '{}' OR jsonb_exists(rename_facts, 'hosts')").order(:id).select { _1.instance_name == from }
    inherited = { "tunnels" => earlier.flat_map(&:left_tunnels).uniq, "hostname" => earlier.filter_map { |change| change.rename_left["hostname"] }.first }
    names = change.names_left_of_rename(earlier)
    earlier.each { _1.rename_done!(tunnels: _1.left_tunnels, hostname: true) }
    change.update!(rename_facts: change.rename_facts.merge(names).merge("renamed_at" => next_renamed_at, "left" => change.left_of_rename(inherited)))
    instance.update!(name: to, address: "module.#{to}", dns_name: change.dns_to, file_values: values)
    Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::INSTANCE_RENAMED, target: instance, changes: { "name" => [ from, to ], "dns_name" => [ change.dns_from, change.dns_to ], "change_request" => change.id })
  end

  # Now, or just after the last rename when the clock was set back since: a tunnel's record takes in only what is later than
  # the last it has. Under rename_records!'s lock.
  def self.next_renamed_at
    last = ChangeRequest.where(kind: "rename").pluck(Arel.sql("rename_facts->>'renamed_at'")).compact.max
    now = Time.current
    now = [ now, Time.zone.parse(last) + Rational(1, 1_000_000) ].max if last
    now.iso8601(6)
  end
  private_class_method :next_renamed_at

  # Moves a VM's row, its services and backup policy, its backup, service and size history, and its PostgreSQL reads
  # from one tenant to another, inside the caller's transaction: a move's step 5 (Runs::MoveWork) and the console's own move by hand
  # (ConsoleMove). Runs and changes keep the tenant they ran in; backups in the bucket are keyed by the VM's name.
  def self.move_records!(name:, from:, to:)
    InstanceService.where(tenant: to, name:).delete_all # a mirror of main's file, made again by the next plan
    current.where(tenant: from, name:).update_all(tenant: to, updated_at: Time.current) # a removed row of the name stays its history
    MOVED_RECORDS.each { _1.constantize.where(tenant: from, name:).update_all(tenant: to) }
  end
end

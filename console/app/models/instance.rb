# A VM in a tenant's Terraform root (P1-IMPORT, FR-1.2), as the root's latest plan saw it: declared in git, held in
# state, and observed in vSphere. Written by Runs::PlanJob; protected is set by hand (bin/rails instances:protect).
class Instance < ApplicationRecord
  belongs_to :last_plan_run, class_name: "Run", optional: true
  # The ports it exposes (ACCESS-PORTS): the console's database only, ADR 0001's exception.
  has_many :port_exposures, -> { order(:name) }, dependent: :delete_all

  # tenant: the key of the tenant whose root holds its file (legacy/fleet, or fleet for a new tenant).
  validates :tenant, inclusion: { in: ->(_) { Tenants::Roots.tenants } }
  validates :name, presence: true, uniqueness: { scope: :tenant }

  scope :current, -> { where(removed_at: nil) }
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

  # The console build it was created from (FR-3.3), by its OVA, or nil.
  def image = ovf_path && Image.find_by(ova_path: ovf_path)

  def drifted? = drift.any? || !in_git || !in_state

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

  # The records keyed by tenant that follow a VM moved into another tenant (ADR 0023 point 5, step 5): besides its row.
  MOVED_RECORDS = [ "InstanceService", "BackupCheck", "ServiceCheck", "SizeSample", "PostgresRead" ].freeze

  # Moves a VM's row, its services and backup policy, its backup, service and size history, and its PostgreSQL reads
  # from one tenant to another, inside the caller's transaction: a move's step 5 (Runs::MoveWork) and the console's own move by hand
  # (ConsoleMove). Runs and changes keep the tenant they ran in; backups in the bucket are keyed by the VM's name.
  def self.move_records!(name:, from:, to:)
    InstanceService.where(tenant: to, name:).delete_all # a mirror of main's file, made again by the next plan
    current.where(tenant: from, name:).update_all(tenant: to, updated_at: Time.current) # a removed row of the name stays its history
    MOVED_RECORDS.each { _1.constantize.where(tenant: from, name:).update_all(tenant: to) }
  end
end

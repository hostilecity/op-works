# A VM in a project's Terraform root (P1-IMPORT, FR-1.2), as the project's latest plan saw it: declared in git, held in
# state, and observed in vSphere. Written by Runs::PlanJob; protected is set by hand (bin/rails instances:protect).
class Instance < ApplicationRecord
  belongs_to :last_plan_run, class_name: "Run", optional: true

  validates :project, inclusion: { in: ->(_) { Rails.configuration.x.console.fetch(:projects) } }
  validates :name, presence: true, uniqueness: { scope: :project }

  scope :current, -> { where(removed_at: nil) }
  scope :in_project, ->(project) { project ? where(project:) : all }

  def audit_label = "#{name} (#{project})"

  def size
    return nil unless num_cpus && memory_mb

    gb = (memory_mb / 1024.0)
    "#{num_cpus} vCPU, #{gb == gb.floor ? gb.to_i : gb.round(1)} GB#{", #{disk_gb} GB" if disk_gb}"
  end

  def running? = power_state == "on"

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
end

# What an Ansible check found on one instance (P4-INSTALL, FR-4.2, AC-4.2): ansible-playbook --check --diff, which
# changes nothing. in_sync: no task would change. drifted: changed_tasks would. failed: the check didn't finish
# (unreachable, a task failed, or the run stopped), so it says nothing of drift.
class ServiceCheck < ApplicationRecord
  STATES = %w[in_sync drifted failed].freeze

  belongs_to :run

  validates :state, inclusion: { in: STATES }
  validates :name, presence: true

  def self.latest_for(instance) = where(project: instance.project, name: instance.name).order(checked_at: :desc, id: :desc).first
end
